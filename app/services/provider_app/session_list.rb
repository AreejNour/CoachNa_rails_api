module ProviderApp
  # Sessions from the last 7 days onward that have clients booked, with who booked each (first names only)
  # and the client's attendance mark, oldest first. A cancelled slot whose booking was cancelled with a
  # replacement proposal (a client cancel that was moved, or a staff cancel with a proposal) is listed too:
  # its booking is no longer `booked`, so it is found through `bookings.cancelled_by`.
  # `scope` is the provider's slots (already narrowed for an academy coach); `coach_id` optionally
  # narrows to one coach, where the owner's id also matches the owner's own (coach_id NULL) slots.
  # `added: true` (the admin's page) also lists upcoming one-off sessions nobody is in yet, so one added by
  # mistake can be found and fixed.
  module SessionList
    RECENT_DAYS = 7

    # `range` (start...end) replaces the usual window, for the calendar's months.
    def self.call(provider:, scope:, days: nil, coach_id: nil, range: nil, added: false)
      owner = provider.gym_users.find_by(is_owner: true)
      base = scope.where(starts_at: range || (RECENT_DAYS.days.ago..days.days.from_now))
      # Also listed: any slot with a cancelled-by booking (a client cancel is shown even on an open, bookable slot).
      moved = base.where(id: Booking.where.not(cancelled_by: nil).select(:slot_id))
      slots = base.where(id: Booking.active.select(:slot_id)).or(moved)
      slots = slots.or(base.open.upcoming.standing.where(rule_id: nil)) if added
      slots = slots.includes(:branch, :coach, :rule, bookings: [ :client, :child, :replacement_requests, { switched_to: { slot: %i[branch coach] } } ])
                   .order(:starts_at, :id)
      slots = filter_by_coach(slots, coach_id, owner) if coach_id.present?

      { sessions: slots.map { |slot| json(slot, owner) } }
    end

    def self.filter_by_coach(slots, coach_id, owner)
      owner && coach_id == owner.id ? slots.where(coach_id: [ nil, owner.id ]) : slots.where(coach_id: coach_id)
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

    def self.json(slot, owner)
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
        sport: slot.sport,
        capacity: slot.capacity,
        # Seats the weekly group keeps for the coach's own members, outside `capacity`.
        memberSeats: slot.rule&.member_seats.to_i,
        bookedCount: slot.booked_count,
        branch: { id: slot.branch.id, name: slot.branch.name },
        coach: coach && { id: coach.id, name: coach.name, removed: coach.status == "removed" },
        cancelledAt: slot.cancelled_at&.iso8601,
        cancelReason: slot.cancel_reason,
        rescheduledFrom: slot.rescheduled_from&.iso8601,
        rescheduleNote: slot.reschedule_note,
        coachChangedFrom: slot.coach_changed_from_name,
        coachChangeNote: slot.coach_change_note,
        cancelledByAdmin: slot.cancelled_by_admin,
        rescheduledByAdmin: slot.rescheduled_by_admin,
        coachChangedByAdmin: slot.coach_changed_by_admin,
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
  end
end
