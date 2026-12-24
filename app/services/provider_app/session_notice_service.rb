module ProviderApp
  # Who hears that a session changed, as notification requests for Notify.row. The words are the Node catalog's
  # (src/notify/catalog/sessions.ts); the requests carry ids and what the message states about the change (D9), and Node reads
  # the names when it sends. Who is told is decided here.
  class SessionNoticeService
    # `change`: a SessionChangeDto. `by`: the provider's GymUser, or a CoachNa AdminUser.
    def initialize(change, by:) = (@change, @by = change, by)

    # Its clients, then the new coach, the one who had it, and the owner when CoachNa did it. Nobody hears twice, or of what
    # they did themselves. An academy that hides its coaches (A1): its clients aren't told, a coach change is nothing to them.
    def given(note:)
      [ *(@change.people.map { client_given(_1, note) } unless hidden_coaches?),
        *handed_over, owner_given ].compact
    end

    # Its clients, each with one message for the places that moved and one for those that couldn't; then the new coach and the one
    # who had it, or its coach when that stays; and the owner when CoachNa did it. `people`: from SubscriptionService.
    def moved(people, note:)
      clients = people.group_by { _1.booking.client_id }.sort_by(&:first).flat_map do |_, mine|
        came, left = mine.partition(&:moved?)
        [ (client_moved(came, note) if came.any?), (choose_time(left, note) if left.any?) ]
      end
      [ *clients, *(handed_over if @change.other_coach), *moved_staff ].compact
    end

    # Its clients, each once, also with several places; then its coach, or the owner and its coach when CoachNa did it.
    # `people`: from SubscriptionService.
    def cancelled(people, reason:)
      clients = people.group_by { _1.booking.client_id }.sort_by(&:first).map { |_, mine| client_cancelled(mine, reason) }
      [ *clients, *cancelled_staff ]
    end

    private

    def session = @change.session

    # A1: the academy hides its coaches from clients, so nothing a client gets names or points at one.
    def hidden_coaches? = @change.provider.coaches_hidden?

    # A time as the message states it (zod's datetime: UTC with "Z").
    def iso(time) = time.utc.iso8601(3)
    def starts_at = iso(session.starts_at)

    # The new coach as the old WhatsApp payload carried it (Node no longer checks it: no WhatsApp since 2026-12-23): none for the
    # owner. When the coach stays, the session's.
    def checked_coach_id
      coach = @change.other_coach
      coach ? (coach.id unless coach.is_owner) : session.coach_id
    end

    # No WhatsApp for client session messages (owner decision 2026-12-23). One without an email address gets no email: Node's
    # rules decide.
    def client_request(type, client_id, booking_id, facts, email: true)
      { type: type, channels: [ "in_app", "push", ("email" if email) ].compact,
        to: { type: "client", id: client_id }, refs: { slotId: session.id, bookingId: booking_id }.compact, facts: facts }
    end

    def client_given(person, note)
      facts = { startsAt: starts_at, branchId: session.branch_id, coachId: checked_coach_id, newCoachId: @change.new_coach.id,
                oldCoachName: @change.coach&.name.to_s, note: note }.compact
      client_request("session.coach_changed.client", person.client.id, person.booking_id, facts)
    end

    # What a tap opens: a booked place; nothing while it is only a held seat, which the client doesn't see as a session.
    # Coaches hidden (A1): no coach, so the words name none (a move's coach is never checked before sending).
    def client_moved(people, note)
      coaches = hidden_coaches? ? {} : { coachId: checked_coach_id, newCoachId: @change.other_coach&.id }
      facts = { startsAt: iso(@change.starts_at), oldStartsAt: starts_at, oldBranchId: session.branch_id, branchId: @change.other_branch&.id,
                **coaches, note: note }.compact
      client_request("session.rescheduled.client", people.first.booking.client_id, people.find { !_1.paying? }&.booking&.id, facts)
    end

    # "Choose another time", to a client who can't come to the new one: why, and what they got back. For them it is a cancelled
    # session, emailed as one, if they had booked.
    def choose_time(people, note)
      person, only_paying = people.find(&:outcome) || people.first, people.all?(&:paying?)
      facts = { startsAt: iso(@change.starts_at), oldStartsAt: starts_at, oldBranchId: session.branch_id, why: person.why,
                outcome: (SessionCancellation.email_outcome(person.outcome) if person.outcome), paying: (true if only_paying), note: note }.compact
      client_request("session.choose_time.client", people.first.booking.client_id, (person.booking.id unless person.paying?), facts, email: !only_paying)
    end

    # With several places on one package, the last one's outcome says how many are left in the end.
    # A single session's client may take another session with the same payment instead of the refund (coaches_api
    # switch-options.ts), while the place still runs; the notice then opens that booking.
    def client_cancelled(people, reason)
      outcome = people.filter_map(&:outcome).last
      choose = outcome&.fetch(:type) == "refund" && !@change.gym? && @change.provider.status == "approved"
      opens = (people.find { _1.outcome&.fetch(:type) == "refund" } if choose) || people.first
      facts = { startsAt: starts_at, coachId: session.coach_id, reason: reason, outcome: (SessionCancellation.email_outcome(outcome) if outcome),
                chooseInstead: choose }.compact
      # No WhatsApp for a cancelled session (owner, 2026-12-23). One without an email address gets no email: Node's rules decide.
      { type: "session.cancelled.client", channels: %w[in_app push email], to: { type: "client", id: people.first.booking.client_id },
        refs: { bookingId: opens.booking.id }, facts: facts }
    end

    # Its coach, unless they did it themselves; from CoachNa the owner and its coach. Removed people are not told. A gym's people
    # keep no list: the rules give them the push only.
    def cancelled_staff
      if @by.is_a?(AdminUser)
        runner = @change.runner
        return [ @change.owner, runner ].compact.uniq(&:id).reject { _1.status == "removed" }
                                       .map { staff_cancelled("session.cancelled.staff_by_admin", _1, runner) }
      end

      coach = @change.coach
      return [] if coach.nil? || coach.status == "removed" || (@by.is_a?(GymUser) && coach.id == @by.id)

      [ staff_cancelled("session.cancelled.staff", coach, coach) ]
    end

    # A2: the gym user who did it already knows; Node then sends the owner no copy forwarded for a coach without app access.
    def actor_knows = @by.is_a?(GymUser) ? { known_to: [ @by.id ] } : {}

    # `runner`: who runs it, for the push to open their calendar.
    def staff_cancelled(type, person, runner)
      { type: type, channels: %w[in_app push], to: { type: "provider", id: person.id }, refs: { slotId: session.id },
        facts: { startsAt: starts_at, coachId: runner&.id }.compact, **actor_knows }
    end

    def handed_over
      [ staff_change("session.assigned.staff", @change.new_coach, coach_id: @change.new_coach.id),
        staff_change("session.unassigned.staff", @change.coach, coach_id: @change.coach&.id, new_coach_id: @change.new_coach.id) ]
    end

    def owner_given
      owner = @change.owner
      return unless @by.is_a?(AdminUser) && owner && [ @change.new_coach.id, @change.coach&.id ].exclude?(owner.id)

      staff_change("session.coach_changed.staff_by_admin", owner, coach_id: @change.new_coach.id)
    end

    # Whoever runs it, when that stays; from CoachNa the owner and whoever runs it, unless they just heard they got it or lost it.
    def moved_staff
      unless @by.is_a?(AdminUser)
        return [] if @change.other_coach

        return [ staff_change("session.rescheduled.staff", @change.coach, coach_id: @change.coach&.id) ]
      end

      told = @change.other_coach ? [ @change.other_coach.id, @change.coach&.id ] : []
      runner = @change.runner
      [ @change.owner, runner ].compact.uniq(&:id).reject { told.include?(_1.id) }
                               .map { staff_change("session.rescheduled.staff_by_admin", _1, coach_id: runner&.id) }
    end

    # The session where it is now (SessionCoachPush.line): its time and branch after the change. Not to one who did it themselves,
    # nor to a removed one. A gym's people keep no list: the rules give them the push only.
    def staff_change(type, person, coach_id:, new_coach_id: nil)
      return if person.nil? || person.status == "removed" || (@by.is_a?(GymUser) && person.id == @by.id)

      { type: type, channels: %w[in_app push], to: { type: "provider", id: person.id }, refs: { slotId: session.id },
        facts: { startsAt: iso(@change.starts_at), branchId: @change.other_branch&.id || session.branch_id, coachId: coach_id, newCoachId: new_coach_id }.compact,
        **actor_knows }
    end
  end
end
