# Lock: only the academy's own row (FOR NO KEY UPDATE), the one every change of sports takes, taken before the read (lock_place!), so
# two sports changes at once can't leave a sold package with a sport nobody teaches. Every other row changes only if its version (xmin) is the one read,
# and a last look finds a booking or a session made meanwhile. Approved by the project owner 2026-12-22
# (docs/superpowers/plans/2026-12-22-step-9-remove-coach.md, G2).
# Changed rows are found by id (LATERAL, then the row itself), as the delete-account save does (approved 2026-12-22, step 14
# part 2, D3): joined to the list, Postgres read every package in the app.
# Locks: also the academy's provider_sports rows (documents mark), approved 2026-12-23.
module ProviderApp
  # Saves a coach's removal in one transaction, one statement for each kind of change.
  class RemoveCoachWriter
    # Something changed since it was read. Nothing is saved; read again and decide again.
    Changed = Class.new(StandardError)

    SESSION_COLUMNS = { status: "text", cancelled_at: "timestamptz", closed_at: "timestamptz", rule_id: "uuid", sport_id: "uuid" }.freeze

    def self.save!(plan) = new(plan).save!

    def initialize(plan) = @plan = plan

    # The academy's row, taken at the start of each try, before anything is read (RemoveCoachOrchestrator): a sports change at the
    # same moment waits for us, or we wait for it and then read what it saved.
    def self.lock_place!(provider_id)
      ActiveRecord::Base.lease_connection.select_value(
        ActiveRecord::Base.sanitize_sql_array([ "SELECT id FROM providers WHERE id = ? FOR NO KEY UPDATE", provider_id ])
      )
    end

    def save!
      ActiveRecord::Base.transaction do
        # The weekly times first: the hourly job holds the ones it is adding sessions to, so this waits for it to commit, and the
        # last look below then sees what it added.
        update("availability_rules", @plan.changed_times, published: "bool", sport_id: "uuid")
        raise Changed if booked_meanwhile? || unseen_session?

        expect(1, run("UPDATE gym_users SET status = 'removed', updated_at = :now WHERE id = :id AND xmin::text = :version", id: coach_id, version: @plan.coach["version"]))
        run("DELETE FROM coach_sports WHERE gym_user_id = :id", id: coach_id)
        run("DELETE FROM provider_refresh_tokens WHERE gym_user_id = :id", id: coach_id)
        delete_sessions
        update_sessions
        update("provider_packages", @plan.changed_packages, archived_at: "timestamptz")
        # A3: the coach no longer holds a set. Last, so a save waiting for these rows sees this one.
        DocumentsMark.refresh!(provider_id: @plan.place[:id])
      end
    end

    private

    def coach_id = @plan.coach["id"]

    # Somebody booked one of the coach's sessions ahead since we read: the removal is refused when read again.
    def booked_meanwhile?
      connection.select_value(sql(<<~SQL, id: coach_id, provider_id: @plan.place[:id]))
        SELECT EXISTS (SELECT 1 FROM session_slots s WHERE s.provider_id = :provider_id AND s.coach_id = :id AND s.status = 'open' AND s.starts_at > :now
                       AND EXISTS (SELECT 1 FROM bookings b WHERE b.slot_id = s.id AND b.status IN ('booked', 'pending_payment')))
      SQL
    end

    # A session of the coach, or of their weekly times, that we never read: made meanwhile (the hourly job, the owner).
    def unseen_session?
      connection.select_value(sql(<<~SQL, id: coach_id, provider_id: @plan.place[:id], times: list(@plan.coach_time_ids), loaded: list(@plan.loaded_session_ids)))
        SELECT EXISTS (SELECT 1 FROM session_slots WHERE provider_id = :provider_id AND starts_at >= :now AND id <> ALL (CAST(:loaded AS uuid[]))
                       AND (coach_id = :id OR rule_id = ANY (CAST(:times AS uuid[]))))
      SQL
    end

    def delete_sessions
      rows = @plan.deleted_sessions.map { { id: _1["id"], version: _1["version"] } }
      return if rows.empty?

      expect(rows.size, run("DELETE FROM session_slots t USING jsonb_to_recordset(:rows) w(id uuid, version text) WHERE t.id = w.id AND t.xmin::text = w.version", rows: rows.to_json))
    end

    def update_sessions = update("session_slots", @plan.changed_sessions, **SESSION_COLUMNS)

    def update(table, rows, **columns)
      return if rows.empty?

      json = rows.map { |row| { id: row["id"], version: row["version"], **columns.keys.to_h { [ _1, exact(row[_1.to_s]) ] } } }.to_json
      expect(rows.size, run(<<~SQL, rows: json))
        UPDATE #{table} t SET #{columns.keys.map { "#{_1} = w.#{_1}" }.join(", ")}, updated_at = :now
        FROM jsonb_to_recordset(:rows) w(id uuid, version text, #{columns.map { |name, type| "#{name} #{type}" }.join(", ")})
        CROSS JOIN LATERAL (SELECT x.ctid AS row FROM #{table} x WHERE x.id = w.id OFFSET 0) l
        WHERE t.ctid = l.row AND t.xmin::text = w.version
      SQL
    end

    def expect(count, touched) = (raise Changed if touched != count)
    def run(statement, **binds) = connection.update(sql(statement, **binds), "Remove coach")
    def connection = ActiveRecord::Base.lease_connection
    def sql(statement, **binds) = ActiveRecord::Base.sanitize_sql_array([ statement, { now: @plan.now, **binds } ])
    def list(ids) = "{#{ids.join(",")}}" # never a NULL inside: nothing would match, without an error
    def exact(value) = value.respond_to?(:iso8601) ? value.utc.iso8601(6) : value
  end
end
