# Lock: only the sessions this save changes or deletes, in id order, as the first statement. Chosen by the project owner
# 2026-12-17: a client's purchase takes its sessions in the same order, so neither waits for the other forever. Nothing else
# is locked: two people saving the same coach at the same moment can both add a time at one hour (accepted the same day).
# Also accepted 2026-12-17: between our read and our write, a client may book another session of the coach at a new time's
# hour (both stay, nobody is told), and the branch may be hidden or get another session length.
module ProviderApp
  # Saves the rows in one transaction, one statement for each kind of change. A row is changed or deleted only if nobody
  # changed it since it was read.
  class WeeklyTimesWriter
    # Something changed since it was read. Nothing is saved; read again and decide again.
    Changed = Class.new(StandardError)

    TIME_COLUMNS = { branch_id: "uuid", coach_id: "uuid", kind: "text", weekday: "int", start_time: "time", end_time: "time", capacity: "int", member_seats: "int", audience: "text",
                     sport_id: "uuid", published: "bool", note: "text" }.freeze
    SESSION_COLUMNS = { branch_id: "uuid", coach_id: "uuid", rule_id: "uuid", rule_starts_at: "timestamptz", kind: "text", ends_at: "timestamptz", capacity: "int", status: "text",
                        cancelled_at: "timestamptz", closed_at: "timestamptz", audience: "text", sport_id: "uuid" }.freeze

    def self.save!(rows) = new(rows).save!

    def initialize(rows) = @rows = rows

    def save!
      return if nothing_to_save?

      ActiveRecord::Base.transaction do
        lock_sessions
        change_branch
        delete("availability_rules", @rows.delete_times)
        delete("session_slots", @rows.delete_sessions)
        update("session_slots", SESSION_COLUMNS, @rows.update_sessions)
        update("availability_rules", TIME_COLUMNS, @rows.update_times)
        settle_sessions_not_loaded
        AvailabilityRule.insert_all!(@rows.insert_times) if @rows.insert_times.any?
        SessionSlot.insert_all(@rows.insert_sessions) if @rows.insert_sessions.any? # skips a start that is there already
      end
    end

    private

    def nothing_to_save? = @rows.to_h.except(:now, :loaded_session_ids).values.all?(&:blank?)

    def lock_sessions
      ids = (@rows.delete_sessions + @rows.update_sessions).pluck(:id)
      run("SELECT id FROM session_slots WHERE id IN (:ids) ORDER BY id FOR UPDATE", ids: ids) if ids.any?
    end

    def change_branch
      run("UPDATE branches SET session_minutes = :session_minutes, updated_at = :now WHERE id = :id", **@rows.branch) if @rows.branch
    end

    def delete(table, rows)
      return if rows.empty?

      expect(rows, run("DELETE FROM #{table} t USING jsonb_to_recordset(:rows) w(id uuid, version text) WHERE t.id = w.id AND t.xmin::text = w.version", rows: rows.to_json))
    end

    def update(table, columns, rows)
      return if rows.empty?

      expect(rows, run(<<~SQL, rows: rows.map { |row| row.transform_values { exact(_1) } }.to_json))
        UPDATE #{table} t SET #{columns.keys.map { "#{_1} = w.#{_1}" }.join(", ")}, updated_at = :now
        FROM jsonb_to_recordset(:rows) w(id uuid, version text, #{columns.map { |name, type| "#{name} #{type}" }.join(", ")})
        WHERE t.id = w.id AND t.xmin::text = w.version
      SQL
    end

    # Past sessions of deleted times weren't loaded: they leave the time too, and keep the date they had in it. A coming one
    # we didn't know of was added by the hourly job since we read (it holds the weekly time while it adds, so our change
    # above waited for it).
    def settle_sessions_not_loaded
      deleted, changed = @rows.delete_times.pluck(:id), @rows.update_times.pluck(:id)
      return if deleted.empty? && changed.empty?

      late = ActiveRecord::Base.lease_connection.select_value(sql(<<~SQL, deleted: list(deleted), touched: list(deleted + changed), loaded: list(@rows.loaded_session_ids)))
        WITH past AS (
          UPDATE session_slots SET rule_id = NULL, rule_starts_at = COALESCE(rule_starts_at, starts_at), updated_at = :now
          WHERE rule_id = ANY (CAST(:deleted AS uuid[])) AND starts_at < :now
        )
        SELECT count(*) FROM session_slots WHERE rule_id = ANY (CAST(:touched AS uuid[])) AND starts_at >= :now AND id <> ALL (CAST(:loaded AS uuid[]))
      SQL
      raise Changed if late.positive?
    end

    def expect(rows, touched) = (raise Changed if touched != rows.size)
    def run(statement, **binds) = ActiveRecord::Base.lease_connection.exec_update(sql(statement, **binds), "Weekly times")
    def sql(statement, **binds) = ActiveRecord::Base.sanitize_sql_array([ statement, { now: @rows.now, **binds } ])
    def list(ids) = "{#{ids.join(",")}}" # never a NULL inside: nothing would match, without an error
    def exact(value) = value.respond_to?(:iso8601) ? value.utc.iso8601(6) : value
  end
end
