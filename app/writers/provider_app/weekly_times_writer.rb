# Lock: only the sessions this save changes or deletes, in id order, as the first statement. Chosen by the project owner
# 2026-12-17: a client's purchase takes its sessions in the same order, so neither waits for the other forever. Nothing else
# is locked: two people saving the same coach at the same moment can both add a time at one hour (accepted the same day).
# Also accepted 2026-12-17: between our read and our write, a client may book another session of the coach at a new time's
# hour (both stay, nobody is told), and the branch may be hidden or get another session length.
# A4 lock (option 2, approved by the owner 2026-12-23): the academy-wide save also locks the academy's own row FOR NO KEY UPDATE,
# after its sessions (the order BranchHiding.hide! takes them in), and checks the open branches are still the ones it copied the
# timetable to; else Changed. Branch create and reopen take the same row lock (FillBranchTimetableOrchestrator), so a branch added
# meanwhile can't miss a time. A second academy-wide save waits until the first commits; bookings don't (they take no such lock).
# A4 review fixes 1 and 2, approved by the owner 2026-12-24: the academy row is locked in one statement and its open branches are
# read in a second one (one more query), so a branch added or hidden while we waited is seen; BranchHiding.open! takes the
# upcoming sessions before the academy row too (sessions, then academy, everywhere), and a deadlock goes the 409 retry path.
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
        lock_place
        change_branch
        delete("availability_rules", @rows.delete_times)
        delete("session_slots", @rows.delete_sessions)
        update("session_slots", with_place_facts(SESSION_COLUMNS, @rows.update_sessions), @rows.update_sessions)
        update("availability_rules", with_place_facts(TIME_COLUMNS, @rows.update_times), @rows.update_times)
        settle_sessions_not_loaded
        AvailabilityRule.insert_all!(@rows.insert_times) if @rows.insert_times.any?
        insert_sessions(@rows.insert_sessions) # skips a start that is there already
      end
    end

    private

    def nothing_to_save? = @rows.to_h.except(:now, :loaded_session_ids, :place).values.all?(&:blank?)

    def lock_sessions
      ids = (@rows.delete_sessions + @rows.update_sessions).pluck(:id)
      run("SELECT id FROM session_slots WHERE id IN (:ids) ORDER BY id FOR UPDATE", ids: ids) if ids.any?
    end

    def lock_place
      place = @rows.place.presence or return
      connection = ActiveRecord::Base.lease_connection
      # A4 review fix 1: lock first, read second. Under READ COMMITTED a statement that waited for the lock still reads the
      # snapshot from before the wait, so a branch committed meanwhile would be missed; the second statement sees it.
      found = connection.select_one(sql("SELECT p.schedule_by FROM providers p WHERE p.id = :id FOR NO KEY UPDATE OF p", id: place[:provider_id]))
      raise Changed if found.nil?

      open = connection.select_values(sql("SELECT b.id::text FROM branches b WHERE b.provider_id = :id AND b.status = 'active' ORDER BY b.id", id: place[:provider_id]))
      raise Changed if open != place[:branch_ids]
      # A4 review fix 3: the timetable still belongs to the mode this save planned for (a switch may have committed meanwhile).
      raise Changed if place.key?(:schedule_by) && found["schedule_by"] != place[:schedule_by]
    end

    def change_branch
      return unless @rows.branch

      if @rows.branch[:ids] # A4 review: every open branch of an academy-wide timetable, in one statement
        run("UPDATE branches SET session_minutes = :session_minutes, updated_at = :now WHERE id = ANY (CAST(:ids AS uuid[]))",
            session_minutes: @rows.branch[:session_minutes], ids: list(@rows.branch[:ids]))
      else
        run("UPDATE branches SET session_minutes = :session_minutes, updated_at = :now WHERE id = :id", **@rows.branch)
      end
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

    # One statement for all of them, from one JSON parameter (A4 review fix 10: insert_all type-cast each of thousands of rows in
    # Ruby, about 1 s for 3,200). Returns nothing; a start that is there already is skipped, as insert_all did.
    def insert_sessions(rows)
      return if rows.empty?

      names = rows.flat_map(&:keys).uniq
      types = SessionSlot.columns_hash
      # `update`, not `exec_update`: it empties the query cache too, as insert_all did (what is read after the save is the new rows).
      ActiveRecord::Base.lease_connection.update(sql(<<~SQL, rows: rows.map { |row| row.transform_values { exact(_1) } }.to_json), "Weekly times")
        INSERT INTO session_slots (#{names.join(", ")})
        SELECT #{names.join(", ")} FROM jsonb_to_recordset(:rows) w(#{names.map { "#{_1} #{types.fetch(_1.to_s).sql_type}" }.join(", ")})
        ON CONFLICT DO NOTHING
      SQL
    end

    # D1: whole_place and covered too, when the rows carry them.
    # C: what an open time allows and a session's place and decision, when the rows carry them (migration 0134 in).
    # Sets: a time's set and place there, when the rows carry them (migration 0136 in).
    OPEN_COLUMNS = { kinds: "text[]", audiences: "text[]", at_once: "int", group_size: "int", place: "smallint", decided_at: "timestamptz", set_id: "uuid",
                     set_place: "smallint" }.freeze
    def with_place_facts(columns, rows) = columns.merge(PlaceFacts.columns.merge(OPEN_COLUMNS).select { |name, _| rows.first&.key?(name) })

    def expect(rows, touched) = (raise Changed if touched != rows.size)
    def run(statement, **binds) = ActiveRecord::Base.lease_connection.exec_update(sql(statement, **binds), "Weekly times")
    def sql(statement, **binds) = ActiveRecord::Base.sanitize_sql_array([ statement, { now: @rows.now, **binds } ])
    def list(ids) = "{#{ids.join(",")}}" # never a NULL inside: nothing would match, without an error
    def exact(value) = value.respond_to?(:iso8601) ? value.utc.iso8601(6) : value
  end
end
