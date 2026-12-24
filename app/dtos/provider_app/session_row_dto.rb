module ProviderApp
  # One session as the coach app and the admin's pages show it: with who booked it (first names only) and the client's
  # attendance mark, who cancelled, and who left or switched after a change. Reads only what is already loaded.
  # `owner` stands in for the coach of a session that has none (SessionList.stand_in: nobody at an academy, A4). `coachToBeChosen`:
  # it has no coach yet, the academy will choose one.
  module SessionRowDto
    def self.call(slot, owner)
      coach = slot.coach || owner
      {
        slotId: slot.id,
        startsAt: slot.starts_at.iso8601,
        endsAt: slot.ends_at.iso8601,
        past: slot.starts_at < Time.current,
        kind: slot.kind,
        status: slot.shown_status,
        closed: slot.closed?, # takes no new bookings; whoever is in it stays
        audience: slot.audience,
        **PlaceFacts.json(slot), # wholePlace, covered (D1)
        sport: slot.sport_key,
        capacity: slot.capacity,
        # Seats the weekly group keeps for the coach's own members, outside `capacity`.
        memberSeats: slot.rule&.member_seats.to_i,
        bookedCount: slot.booked_count,
        branch: { id: slot.branch.id, name: slot.branch.name },
        coach: coach && { id: coach.id, name: coach.name, removed: coach.status == "removed" },
        coachToBeChosen: coach.nil?,
        cancelledAt: slot.cancelled_at&.iso8601,
        cancelReason: slot.cancel_reason,
        rescheduledFrom: slot.rescheduled_from&.iso8601,
        rescheduleNote: slot.reschedule_note,
        coachChangedFrom: slot.coach_changed_from_name,
        coachChangeNote: slot.coach_change_note,
        cancelledByAdmin: slot.cancelled_by_admin,
        rescheduledByAdmin: slot.rescheduled_by_admin,
        coachChangedByAdmin: slot.coach_changed_by_admin,
        # Marked finished (by 'coach', 'owner', 'admin', or 'auto' 24 hours after its end); only then clients mark attendance.
        finished: !slot.finished_at.nil?,
        finishedAt: slot.finished_at&.iso8601,
        finishedBy: slot.finished_by,
        **open_json(slot),
        # Clients who cancelled themselves (additive; not in `bookings`): open slots, and slots Node closed when a
        # replacement was accepted (no slot-level canceller). Never on a slot staff cancelled.
        clientCancels: client_cancels(slot),
        # Clients the change didn't suit (additive; not in `bookings`): they left the session and can choose another
        # time, or gave it back (`returned`). Then those who chose one, with where they are now.
        leftClients: former(slot) { _1.left_session && _1.switched_to.nil? }.map { { id: _1.id, clientFirstName: ProviderApp::Attendee.first_name(_1), returned: _1.left_session["returned"] == true } },
        switchedClients: former(slot, &:switched_to).map { { id: _1.id, clientFirstName: ProviderApp::Attendee.first_name(_1), **switched_json(_1.switched_to.slot, owner) } },
        # booked clients, plus (on a cancelled slot) those the staff cancelled with a proposal
        bookings: slot.bookings.select { _1.status == "booked" || (slot.status == "cancelled" && _1.cancelled_by == "staff" && _1.left_session.nil?) }.sort_by { [ _1.created_at, _1.id ] }.map do |booking|
          { id: booking.id, clientFirstName: ProviderApp::Attendee.first_name(booking), child: ProviderApp::Attendee.child_json(booking),
            partySize: booking.party_size,
            attendance: booking.attendance, coming: booking.coming,
            cancelledBy: booking.cancelled_by, attendanceByAdmin: booking.attendance_marked_by_admin, attendanceMarkedAt: booking.attendance_marked_at&.iso8601 }
        end
      }
    end

    def self.client_cancels(slot)
      return [] if slot.status == "cancelled" && slot.cancelled_by

      slot.bookings.select { _1.cancelled_by == "client" && _1.switched_to.nil? }.sort_by { [ _1.cancelled_at || _1.created_at, _1.id ] }.map do |b|
        { id: b.id, clientFirstName: ProviderApp::Attendee.first_name(b), cancelledAt: b.cancelled_at&.iso8601,
          replacement: replacement_json(b.replacement_requests.last) }
      end
    end

    # The outcome of the latest request: waiting / accepted (moved) / declined / withdrawn / expired. A pending
    # one under the accept lead time reads expired, as everywhere else.
    def self.replacement_json(req, now: Time.current)
      return nil unless req

      lapsed = req.status == "pending" && req.starts_at - now < ProviderApp::Replacement::MIN_LEAD
      { status: lapsed ? "expired" : req.status, startsAt: req.starts_at.iso8601, requestedBy: req.requested_by_type }
    end

    def self.former(slot, &) = slot.bookings.select(&).sort_by { [ _1.cancelled_at || _1.created_at, _1.id ] }

    def self.switched_json(slot, owner)
      { startsAt: slot.starts_at.iso8601, branchName: slot.branch.name, coachName: (slot.coach || owner)&.name }
    end

    # C (migration 0134): `kind` and `audience` are null while the session is undecided. `decided`; `openTime`: its weekly time
    # leaves something open (the owner may reopen it when empty); `place`: which of the sessions at once at that start;
    # `decidedBy`: the first name of whom the deciding booking was for (the child's for a child), null when unknown or when that
    # booking has left (ruling: the first booking made since the decision that is still in it, booked or paying).
    def self.open_json(slot)
      return {} unless slot.has_attribute?(:decided_at)

      { decided: !slot.kind.nil?, openTime: slot.rule&.open? || false, place: slot.place, decidedAt: slot.decided_at&.iso8601,
        decidedBy: decided_by(slot), **set_json(slot) }
    end

    # Sets (plan 2026-12-24, Task 5): the set of the session's weekly time and its place there ("Session 2"), so that the owner's
    # week shows a set's sessions at one start together; both null for a time with one session, or a session with no weekly time.
    def self.set_json(slot)
      set_id, set_place = slot.rule ? SessionSets.of(slot.rule) : [ nil, nil ]
      { setId: set_id, setPlace: set_place }
    end

    # Public: SlotJson gives it too when the slot's bookings are loaded.
    def self.decided_by(slot)
      return if slot.kind.nil? || slot.decided_at.nil? || !slot.rule&.open?

      first = slot.bookings.select { _1.created_at && _1.created_at >= slot.decided_at - 1.minute }.min_by { [ _1.created_at, _1.id ] }
      ProviderApp::Attendee.first_name(first) if first && %w[booked pending_payment].include?(first.status)
    end

    private_class_method :client_cancels, :replacement_json, :former, :switched_json, :open_json, :set_json
  end
end
