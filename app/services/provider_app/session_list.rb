module ProviderApp
  # Sessions from the last 7 days onward that have clients booked, with who booked each (first names only)
  # and the client's attendance mark, oldest first. A cancelled slot whose booking was cancelled with a
  # replacement proposal (a client cancel that was moved, or a staff cancel with a proposal) is listed too:
  # its booking is no longer `booked`, so it is found through `bookings.cancelled_by`.
  # `scope` is the provider's slots (already narrowed for an academy coach); `coach_id` optionally
  # narrows to one coach, where the owner's id also matches the owner's own (coach_id NULL) slots.
  module SessionList
    RECENT_DAYS = 7

    def self.call(provider:, scope:, days:, coach_id: nil)
      owner = provider.gym_users.find_by(is_owner: true)
      base = scope.where(starts_at: RECENT_DAYS.days.ago..days.days.from_now)
      moved = base.where(status: "cancelled", id: Booking.where.not(cancelled_by: nil).select(:slot_id))
      slots = base.where(id: Booking.active.select(:slot_id)).or(moved)
                  .includes(:branch, :coach, bookings: :client)
                  .order(:starts_at, :id)
      slots = filter_by_coach(slots, coach_id, owner) if coach_id.present?

      { sessions: slots.map { |slot| json(slot, owner) } }
    end

    def self.filter_by_coach(slots, coach_id, owner)
      owner && coach_id == owner.id ? slots.where(coach_id: [ nil, owner.id ]) : slots.where(coach_id: coach_id)
    end

    def self.json(slot, owner)
      coach = slot.coach || owner
      {
        slotId: slot.id,
        startsAt: slot.starts_at.iso8601,
        endsAt: slot.ends_at.iso8601,
        past: slot.starts_at < Time.current,
        kind: slot.kind,
        status: slot.status,
        audience: slot.audience,
        capacity: slot.capacity,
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
        bookings: slot.bookings.select { _1.status == "booked" || (slot.status == "cancelled" && _1.cancelled_by) }.sort_by { [ _1.created_at, _1.id ] }.map do |booking|
          { id: booking.id, clientFirstName: booking.client.full_name.to_s.split.first || "", partySize: booking.party_size,
            attendance: booking.attendance, coming: booking.coming,
            cancelledBy: booking.cancelled_by, attendanceByAdmin: booking.attendance_marked_by_admin, attendanceMarkedAt: booking.attendance_marked_at&.iso8601 }
        end
      }
    end
  end
end
