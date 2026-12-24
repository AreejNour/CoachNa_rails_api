# Locks: the request (so it is settled exactly once, whoever answers at the same moment) and the coach's calendar (the key
# SessionCreate.lock_coach! and SessionChangeWriter take), in that order, as the old code did. Every other row changes only if
# its version (xmin) is the one read. Approved by the project owner 2026-12-22 (docs/superpowers/plans/2026-12-22-step-14-part-3.md, E4).
module ProviderApp
  # Saves a coach's "yes" to a client's request in one transaction. A last look for a clash in the coach's calendar, taken under
  # its lock, undoes everything when another session took the hour meanwhile.
  class ReplacementWriter
    # Something changed since it was read. Nothing is saved; read again and decide again.
    Changed = Class.new(StandardError)

    def self.save!(plan, by:) = new(plan, by).save!

    def initialize(plan, by) = (@plan, @by = plan, by)

    def save!
      ActiveRecord::Base.transaction do
        lock_request
        lock_calendar
        change_orig
        change_booking
        change_target
        SessionSlot.insert_all!([ @plan.new_session ]) if @plan.new_session
        Booking.insert_all!([ @plan.new_booking ])
        # A4 review fix 4: the first booking of an academy session with no coach yet asks the owner to choose one.
        @needs_coach = NeedsCoachNotice.first_booking!(slot_ids: [ @plan.new_booking[:slot_id] ], booking_ids: [ @plan.new_booking[:id] ], now: now)
        extend_single
        answer_request
        raise Changed if @plan.clash_check && clash?
        CoachApp::Outbox.save_all!(**messages)
      end
    rescue ActiveRecord::RecordNotUnique
      raise ApiError.new(409, "coach busy")
    end

    private

    def request = @plan.request
    def now = @plan.now

    def lock_request
      row = connection.select_one(sql("SELECT status, xmin::text AS version FROM session_replacement_requests WHERE id = :id FOR UPDATE", id: request["id"]))
      raise Changed unless row && row["status"] == "pending" && row["version"] == request["version"]
    end

    # The owner is both no coach at all and their own id: one key for both. At an academy (no `owner_id`) a session with no coach is
    # nobody's (A4): it locks itself, as SessionCreate.lock_coach!.
    def lock_calendar
      session = @plan.orig_session
      key = "#{request["provider_id"]}:#{session["coach_id"] || @plan.owner_id || "session:#{session["id"]}"}"
      connection.execute(sql("SELECT pg_advisory_xact_lock(hashtext(:key))", key: key))
    end

    def change_orig
      return if @plan.orig.empty?

      sets = @plan.orig.keys.map { "#{_1} = :#{_1}" }.join(", ")
      # C: the client's move empties an open time's session: it opens again (Reopen).
      sets += Reopen.set_sql("session_slots", "CAST(:booked_count AS int)") if @plan.orig.key?(:booked_count)
      expect(sql("UPDATE session_slots SET #{sets}, updated_at = :now WHERE id = :id AND xmin::text = :version",
                 **@plan.orig, id: @plan.orig_session["id"], version: @plan.orig_session["version"]))
    end

    def change_booking
      return if @plan.booking.empty?

      expect(sql("UPDATE bookings SET status = :status, cancelled_by = :cancelled_by, cancelled_at = :cancelled_at WHERE id = :id AND xmin::text = :version",
                 **@plan.booking, id: @plan.old_booking["id"], version: @plan.old_booking["version"]))
    end

    # One more seat taken, only while there is one.
    def change_target
      return unless @plan.target

      expect(sql("UPDATE session_slots SET booked_count = booked_count + 1, updated_at = :now WHERE id = :id AND xmin::text = :version AND booked_count < capacity",
                 id: @plan.target["id"], version: @plan.target["version"]))
    end

    def extend_single
      return unless @plan.extend_to

      sub = @plan.subscription
      expect(sql(<<~SQL, id: sub["id"], version: sub["version"], ends_at: @plan.extend_to))
        UPDATE subscriptions SET ends_at = :ends_at, status = CASE WHEN status = 'ended' AND CAST(:ends_at AS timestamptz) > :now THEN 'active' ELSE status END
        WHERE id = :id AND xmin::text = :version
      SQL
    end

    def answer_request
      connection.update(sql(<<~SQL, id: request["id"], booking_id: @plan.new_booking[:id], by: @by.id))
        UPDATE session_replacement_requests SET status = 'accepted', new_booking_id = :booking_id, decided_at = :now, decided_by_type = 'staff', decided_by_id = :by
        WHERE id = :id
      SQL
    end

    # The last look, under the calendar lock: another of the coach's open sessions over the new time.
    def clash?
      session = @plan.orig_session
      owner_coach = !@plan.owner_id.nil? && (session["coach_id"].nil? || session["coach_id"] == @plan.owner_id)
      coach_ids = "{#{[ session["coach_id"], (@plan.owner_id if owner_coach) ].compact.uniq.join(",")}}"
      asked = { provider_id: request["provider_id"], orig_id: session["id"], new_id: @plan.new_session[:id], coach_ids: coach_ids, owner_coach: owner_coach,
                starts_at: request["starts_at"], ends_at: request["ends_at"] }
      connection.select_value(sql(<<~SQL, **asked))
        SELECT EXISTS (
          SELECT 1 FROM session_slots s
          WHERE s.provider_id = :provider_id AND s.status = 'open' AND (s.closed_at IS NULL OR s.booked_count > 0) AND s.id <> :orig_id AND s.id <> :new_id
            AND (s.coach_id = ANY (CAST(:coach_ids AS uuid[])) OR (:owner_coach AND s.coach_id IS NULL))
            AND s.starts_at < :ends_at AND s.ends_at > :starts_at)
      SQL
    end

    # The client's notification request (Notify.row): the notification service writes the in-app row and sends the push.
    def messages
      { notifications: [], messages: Notify.rows([ @plan.notice, *@needs_coach ], at: now) }
    end

    def expect(statement) = (raise Changed unless connection.update(statement) == 1)
    def connection = ActiveRecord::Base.lease_connection
    def sql(statement, **binds) = ActiveRecord::Base.sanitize_sql_array([ statement, { now: now, **binds } ])
  end
end
