# Lock: only the new coach's calendar, the one the hourly job and the client app take too. Approved by the project owner
# 2026-12-19. Saving weekly times doesn't take it (accepted 2026-12-17).
module ProviderApp
  # Saves a session given to another coach, in one transaction. A row is changed only if nobody changed it since it was read,
  # and everything is undone unless the new coach is still as they were read, with nothing else at that hour.
  class SessionChangeWriter
    # Something changed since it was read. Nothing is saved; read again and decide again.
    Changed = Class.new(StandardError)

    def self.save!(rows) = new(rows).save!

    def initialize(rows) = @rows = rows

    def save!
      ActiveRecord::Base.transaction do
        lock_calendar
        # In id order, as everyone else takes sessions, so two people never wait for each other.
        before, after = @rows.cancel.partition { _1[:id] < @rows.session[:id] }
        cancel(before)
        change_session
        cancel(after)
        check_coach
        CoachApp::Outbox.save_all!(notifications: @rows.notifications, messages: @rows.messages)
      end
    end

    private

    # The same key as SessionCreate.lock_coach!.
    def lock_calendar = connection.execute(sql("SELECT pg_advisory_xact_lock(hashtext(:key))", key: "#{@rows.provider_id}:#{@rows.coach[:id]}"))

    # A booking changes the session's row (its count), so one made since we read is noticed here.
    def change_session
      expect(1, run(<<~SQL, **@rows.session))
        UPDATE session_slots
        SET coach_id = CAST(:coach_id AS uuid), coach_changed_at = :coach_changed_at, coach_changed_from_name = :coach_changed_from_name, coach_change_note = :coach_change_note,
            coach_changed_by = :coach_changed_by, coach_changed_by_admin = :coach_changed_by_admin, closed_at = CAST(:closed_at AS timestamptz), updated_at = :now
        WHERE id = :id AND xmin::text = :version
      SQL
    end

    def cancel(sessions)
      return if sessions.empty?

      expect(sessions.size, run(<<~SQL, rows: sessions.to_json))
        UPDATE session_slots t SET status = 'cancelled', cancelled_at = :now, updated_at = :now
        FROM jsonb_to_recordset(:rows) w(id uuid, version text) WHERE t.id = w.id AND t.xmin::text = w.version
      SQL
    end

    # Last, as a statement of its own: it sees what was saved by whoever we waited for above, such as the owner removing this coach.
    def check_coach
      fine = connection.select_value(sql(<<~SQL, **@rows.coach, provider_id: @rows.provider_id, session_id: @rows.session[:id], starts_at: @rows.starts_at, ends_at: @rows.ends_at))
        SELECT EXISTS (SELECT 1 FROM gym_users WHERE id = :id AND xmin::text = :version) AND NOT EXISTS (
          SELECT 1 FROM session_slots
          WHERE provider_id = :provider_id AND status = 'open' AND (closed_at IS NULL OR booked_count > 0) AND (coach_id = :id OR (:is_owner AND coach_id IS NULL))
            AND starts_at < :ends_at AND ends_at > :starts_at AND id <> :session_id
        )
      SQL
      raise Changed unless fine
    end

    def expect(count, changed) = (raise Changed if changed != count)
    def run(statement, **binds) = connection.exec_update(sql(statement, **binds), "Session change")
    def sql(statement, **binds) = ActiveRecord::Base.sanitize_sql_array([ statement, { now: @rows.now, **binds } ])
    def connection = ActiveRecord::Base.lease_connection
  end
end
