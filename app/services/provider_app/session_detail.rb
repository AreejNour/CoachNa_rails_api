module ProviderApp
  # One session for its own page, whatever its date: the sessions list's row plus each client's package, what was
  # changed and by whom, and (for the owner only) what clients wrote about it. `slot` must already be one that
  # `viewer` (a GymUser) may see.
  module SessionDetail
    module_function

    def call(provider:, slot:, viewer:)
      row = SessionList.json(slot, SessionList.stand_in(provider))
      booked = slot.bookings.index_by(&:id)
      subscriptions = Subscription.where(id: booked.values.map(&:subscription_id)).index_by(&:id)

      row.merge(
        bookings: row[:bookings].map do |item|
          booking = booked.fetch(item[:id])
          subscription = subscriptions[booking.subscription_id]
          # Quick book link: "booking_link" when bought on the place's link, else "app" (also with no subscription row).
          item.merge(clientId: booking.client_id, plan: subscription && Replacement.link(subscription),
                     source: subscription&.source == "booking_link" ? "booking_link" : "app")
        end,
        changes: changes(provider, slot, viewer),
        reviews: viewer.is_owner ? reviews(provider, booked.keys) : []
      )
    end

    # Oldest first. A time closed by a weekly schedule edit has nobody behind it and is not listed.
    def changes(provider, slot, viewer)
      list = []
      if slot.rescheduled_at && slot.rescheduled_from
        list << { kind: "moved", at: slot.rescheduled_at, from: slot.rescheduled_from.iso8601, note: slot.reschedule_note,
                  by: who(provider, viewer, slot.rescheduled_by, slot.rescheduled_by_admin) }
      end
      if slot.coach_changed_at && slot.coach_changed_from_name
        list << { kind: "coach_changed", at: slot.coach_changed_at, from: slot.coach_changed_from_name, note: slot.coach_change_note,
                  by: who(provider, viewer, slot.coach_changed_by, slot.coach_changed_by_admin) }
      end
      if slot.status == "cancelled" && slot.cancelled_at && slot.cancelled_by
        list << { kind: "cancelled", at: slot.cancelled_at, from: nil, note: slot.cancel_reason,
                  by: who(provider, viewer, slot.cancelled_by, slot.cancelled_by_admin) }
      end
      list.sort_by { _1[:at] }.map { _1.merge(at: _1[:at].iso8601) }
    end

    # nil when the person's account is gone.
    def who(provider, viewer, id, admin)
      return { type: "coachna", name: nil } if admin

      user = provider.gym_users.find_by(id: id)
      user && { type: user.id == viewer.id ? "you" : "staff", name: user.name }
    end

    def reviews(provider, booking_ids)
      return [] if provider.kind == "gym"

      provider.training_reviews.where(status: "visible", booking_id: booking_ids).includes(:client, :coach)
              .order(created_at: :desc, id: :desc).map { ReviewList.json(_1) }
    end

    private_class_method :changes, :who, :reviews
  end
end
