# Lock: only the new coach's calendar, the one the hourly job and the client app take too. Approved by the project owner
# 2026-12-19. Saving weekly times doesn't take it (accepted 2026-12-17). Cancelling takes nobody's hour, so no lock at all.
module ProviderApp
  # Saves a session given to another coach, moved or cancelled, in one transaction. A row is changed only if nobody changed it since
  # it was read, and everything is undone when a last look finds something in the way.
  class SessionChangeWriter
    # Something changed since it was read. Nothing is saved; read again and decide again.
    Changed = Class.new(StandardError)

    SESSION_COLUMNS = { coach_id: "uuid", coach_changed_at: "timestamptz", coach_changed_from_name: "text", coach_change_note: "text", coach_changed_by: "uuid",
                        coach_changed_by_admin: "bool", closed_at: "timestamptz", starts_at: "timestamptz", ends_at: "timestamptz", branch_id: "uuid", rule_id: "uuid",
                        rule_starts_at: "timestamptz", booked_count: "int", rescheduled_at: "timestamptz", rescheduled_from: "timestamptz", rescheduled_by: "uuid",
                        rescheduled_by_admin: "bool", reschedule_note: "text", status: "text", cancelled_at: "timestamptz", cancel_reason: "text",
                        cancelled_by: "uuid", cancelled_by_admin: "bool", cancelled_coach_leaving: "bool", needs_coach_reminded: "smallint" }.freeze

    def self.save!(rows) = new(rows).save!

    def initialize(rows) = @rows = rows

    def save!
      ActiveRecord::Base.transaction do
        # The order the client app takes them in, and sessions by id, so two people never wait for each other.
        end_requests unless @rows.kind == :given
        lock_calendar unless @rows.kind == :cancelled
        flag_payments
        flag_shares
        change_sessions
        change_bookings if @rows.kind == :moved
        change_subscriptions
        raise Changed unless @rows.kind == :cancelled ? everyone_settled? : coach_free?
        CoachApp::Outbox.save_all!(notifications: @rows.notifications, messages: @rows.messages)
      end
    end

    private

    # The same key as SessionCreate.lock_coach!: at an academy a session with no coach is on no calendar (A4), and locks itself.
    def lock_calendar
      key = @rows.coach[:id] || (@rows.coach[:is_owner] ? nil : "session:#{@rows.session[:id]}")
      connection.execute(sql("SELECT pg_advisory_xact_lock(hashtext(:key))", key: "#{@rows.provider_id}:#{key}"))
    end

    # The staff tell the client themselves.
    def end_requests
      run(<<~SQL, answered_by: @rows.answered_by, session_id: @rows.session[:id])
        UPDATE session_replacement_requests SET status = 'declined', decided_at = :now, decided_by_type = 'staff', decided_by_id = CAST(:answered_by AS uuid)
        WHERE status = 'pending' AND cancel_kind = 'move' AND booking_id IN (SELECT id FROM bookings WHERE slot_id = :session_id)
      SQL
    end

    def flag_payments
      update(@rows.payments, "UPDATE payments t SET refund_needed_at = :now FROM jsonb_to_recordset(:rows) w(id uuid, version text)")
    end

    # A group booking's shares (Node migration 0135): the group payment paid for others too, so the person's share is flagged.
    def flag_shares
      update(@rows.shares, "UPDATE group_purchase_people t SET refund_needed_at = :now, updated_at = :now FROM jsonb_to_recordset(:rows) w(id uuid, version text)")
    end

    # A weekly time has one session per start. When the one that gives up its place comes after ours by id, ours leaves the weekly
    # time until then.
    def change_sessions
      before, after = @rows.others.partition { _1[:id] < @rows.session[:id] }
      waits = after.any? { _1[:release] }
      make_room(before)
      change_session(waits ? { **@rows.session, rule_id: nil } : @rows.session)
      make_room(after)
      run("UPDATE session_slots SET rule_id = :rule_id WHERE id = :id", rule_id: @rows.rule_id, id: @rows.session[:id]) if waits
    end

    # A booking changes the session's row (its count), so one made since we read is noticed here.
    def change_session(row)
      set = SESSION_COLUMNS.slice(*row.keys).map { |name, type| "#{name} = CAST(:#{name} AS #{type})" }.join(", ")
      # C: those who don't come along leave an open time's session empty: it opens again (ProviderApp::Reopen).
      set += Reopen.set_sql("session_slots", "CAST(:booked_count AS int)") if row.key?(:booked_count)
      expect(1, run("UPDATE session_slots SET #{set}, updated_at = :now WHERE id = :id AND xmin::text = :version", **row))
    end

    def make_room(sessions)
      update(sessions, <<~SQL)
        UPDATE session_slots t
        SET status = CASE WHEN w.cancel THEN 'cancelled' ELSE t.status END, cancelled_at = CASE WHEN w.cancel THEN :now ELSE t.cancelled_at END,
            rule_id = CASE WHEN w.release THEN NULL ELSE t.rule_id END, updated_at = :now
        FROM jsonb_to_recordset(:rows) w(id uuid, version text, cancel bool, release bool)
      SQL
    end

    # Who can't come leaves. Who comes is asked again, with all the reminders of the new time: their answers were for the old one.
    def change_bookings
      left = value(<<~SQL, rows: @rows.left.to_json, was: @rows.was.to_json, session_id: @rows.session[:id], ids: list(@rows.left.pluck(:id)))
        WITH gone AS (
          UPDATE bookings t
          SET status = 'cancelled', cancelled_by = CASE WHEN w.booked THEN 'staff' ELSE t.cancelled_by END, cancelled_at = CASE WHEN w.booked THEN :now ELSE t.cancelled_at END,
              left_session = CASE WHEN w.booked THEN CAST(:was AS jsonb) ELSE t.left_session END
          FROM jsonb_to_recordset(:rows) w(id uuid, version text, booked bool) WHERE t.id = ANY (CAST(:ids AS uuid[])) AND t.id = w.id AND t.xmin::text = w.version
          RETURNING t.id
        ), asked AS (
          UPDATE bookings SET coming = NULL, coming_answered_at = NULL, confirm_first_reminded_at = NULL, confirm_day_reminded_at = NULL, confirm_reminded_at = NULL
          WHERE slot_id = :session_id AND status IN ('booked', 'pending_payment') AND id <> ALL (CAST(:ids AS uuid[]))
        )
        SELECT count(*) FROM gone
      SQL
      expect(@rows.left.size, left)
    end

    def change_subscriptions
      update(@rows.subscriptions, <<~SQL)
        UPDATE subscriptions t SET sessions_used = w.sessions_used, ends_at = w.ends_at, status = w.status
        FROM jsonb_to_recordset(:rows) w(id uuid, version text, sessions_used int, ends_at timestamptz, status text)
      SQL
    end

    # Both are asked last, as a statement of their own: they see what was saved by whoever we waited for above, such as the owner
    # removing this coach, another session at that hour, or an admin's refund of a payment we flag.
    def coach_free?
      value(<<~SQL, **@rows.coach, provider_id: @rows.provider_id, session_id: @rows.session[:id], starts_at: @rows.starts_at, ends_at: @rows.ends_at, paid: list(@rows.payments.pluck(:id)))
        SELECT (CAST(:id AS uuid) IS NULL OR EXISTS (SELECT 1 FROM gym_users WHERE id = CAST(:id AS uuid) AND xmin::text = :version)) AND NOT EXISTS (
          SELECT 1 FROM session_slots
          WHERE provider_id = :provider_id AND status = 'open' AND (closed_at IS NULL OR booked_count > 0) AND (coach_id = CAST(:id AS uuid) OR (:is_owner AND coach_id IS NULL))
            AND starts_at < :ends_at AND ends_at > :starts_at AND id <> :session_id
        ) AND #{NOT_REFUNDED}
      SQL
    end

    # A payment that landed since we read made its booking a booked one, without changing the session: its client would stay in a
    # cancelled session with nothing back.
    def everyone_settled?
      value(<<~SQL, session_id: @rows.session[:id], booked: list(@rows.booked), paid: list(@rows.payments.pluck(:id)))
        SELECT NOT EXISTS (SELECT 1 FROM bookings WHERE slot_id = :session_id AND status = 'booked' AND id <> ALL (CAST(:booked AS uuid[]))) AND #{NOT_REFUNDED}
      SQL
    end

    NOT_REFUNDED = "NOT EXISTS (SELECT 1 FROM payment_refunds WHERE payment_id = ANY (CAST(:paid AS uuid[])))".freeze
    private_constant :NOT_REFUNDED

    # Each row only as it was read; no statement when there are none. With the list of ids Postgres knows how few rows it looks for,
    # and never reads the whole table for them.
    def update(rows, statement)
      return if rows.empty?

      expect(rows.size, run("#{statement} WHERE t.id = ANY (CAST(:ids AS uuid[])) AND t.id = w.id AND t.xmin::text = w.version", rows: rows.to_json, ids: list(rows.pluck(:id))))
    end

    def list(ids) = "{#{ids.join(",")}}" # never a NULL inside: nothing would match, without an error
    def value(statement, **binds) = connection.select_value(sql(statement, **binds))
    def expect(count, changed) = (raise Changed if changed != count)
    def run(statement, **binds) = connection.exec_update(sql(statement, **binds), "Session change")
    def sql(statement, **binds) = ActiveRecord::Base.sanitize_sql_array([ statement, { now: @rows.now, **binds } ])
    def connection = ActiveRecord::Base.lease_connection
  end
end
