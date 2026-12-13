module Admin
  # Ends a coach subscription now on the admin's say-so: status `cancelled`, so access and the chat
  # (open only while `active`) stop. A subscription that is no longer current (ended, cancelled,
  # payment failed, checkout never paid) is left as it is. A training package's or single session's
  # upcoming bookings are cancelled too, so the seats are free for other clients.
  module SubscriptionCancellation
    # Mirrors coaches_api CURRENT_STATUSES (src/db/schema/subscriptions.ts).
    CURRENT_STATUSES = %w[pending_payment awaiting_questionnaire awaiting_plan active].freeze

    # When this call cancelled it: how many upcoming sessions went with it (0 or more, so truthy). False
    # when there was nothing to cancel. Locks the row so a concurrent change can't be overwritten.
    def self.cancel!(subscription)
      return false unless subscription

      subscription.transaction do
        # Seats first, subscription last: the lock order the Node API's payments use.
        seats = subscription.partner_type == "training" ? lock_upcoming(subscription) : []
        subscription.lock!
        next false unless CURRENT_STATUSES.include?(subscription.status)

        free(seats)
        subscription.update!(status: "cancelled")
        seats.size
      end
    end

    # The upcoming paid bookings, with their sessions locked, then the bookings, in id order. A seat still
    # waiting for its payment is left to the Node API, which asks Paymob before it lets go.
    def self.lock_upcoming(subscription)
      taken = Booking.where(subscription_id: subscription.id, status: "booked")
      slots = SessionSlot.open.where(id: taken.select(:slot_id)).where("starts_at > ?", Time.current).order(:id).lock.to_a.index_by(&:id)
      taken.where(slot_id: slots.keys).order(:id).lock.map { |b| [ b, slots[b.slot_id] ] }
    end

    def self.free(seats)
      now = Time.current
      seats.each do |booking, slot|
        booking.update!(status: "cancelled", cancelled_by: "staff", cancelled_at: now)
        slot.update!(booked_count: [ slot.booked_count - 1, 0 ].max)
      end
    end
    private_class_method :lock_upcoming, :free
  end
end
