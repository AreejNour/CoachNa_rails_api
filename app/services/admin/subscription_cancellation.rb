module Admin
  # Ends a coach subscription now on the admin's say-so: status `cancelled`, so access and the chat
  # (open only while `active`) stop. A subscription that is no longer current (ended, cancelled,
  # payment failed, checkout never paid) is left as it is, except training that ran out with sessions still booked
  # ahead (a session moved past the end): those are freed like any other. A training package's or single session's
  # upcoming bookings are cancelled too, so the seats are free for other clients, and their coaches (and the
  # owner) are told, through Notify. The client hears from whoever ends it (Admin::PaymentRefund).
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
        next false unless CURRENT_STATUSES.include?(subscription.status) || (subscription.status == "ended" && seats.any?)

        free(seats)
        tell_staff!(subscription, seats)
        subscription.update!(status: "cancelled")
        seats.size
      end
    end

    # Whether `cancel!` has something to do: what the refund form offers.
    def self.endable?(subscription)
      CURRENT_STATUSES.include?(subscription.status) || (subscription.status == "ended" && upcoming_count(subscription).positive?)
    end

    # How many sessions would go with it.
    def self.upcoming_count(subscription)
      return 0 unless subscription.partner_type == "training"

      SessionSlot.open.where(id: booked(subscription).select(:slot_id)).where("starts_at > ?", Time.current).count
    end

    def self.booked(subscription) = Booking.where(subscription_id: subscription.id, status: "booked")

    # The upcoming paid bookings, with their sessions locked, then the bookings, in id order. A seat still
    # waiting for its payment is left to the Node API, which asks Paymob before it lets go.
    def self.lock_upcoming(subscription)
      taken = booked(subscription)
      slots = SessionSlot.open.where(id: taken.select(:slot_id)).where("starts_at > ?", Time.current).order(:id).lock.to_a.index_by(&:id)
      taken.where(slot_id: slots.keys).order(:id).lock.map { |b| [ b, slots[b.slot_id] ] }
    end

    def self.free(seats)
      now = Time.current
      seats.each do |booking, slot|
        booking.update!(status: "cancelled", cancelled_by: "staff", cancelled_at: now)
        # C: the seat back in one statement, which also opens an open time's session again when it empties (ProviderApp::Reopen).
        left = "GREATEST(session_slots.booked_count - 1, 0)"
        SessionSlot.where(id: slot.id).update_all("booked_count = #{left}#{ProviderApp::Reopen.set_sql("session_slots", left)}, updated_at = #{SessionSlot.connection.quote(now)}")
        slot.booked_count = [ slot.booked_count - 1, 0 ].max
      end
    end

    # One notice each, in one insert: the owner about all of them, a coach about their own (a removed one hears nothing). The words:
    # Node's session.client_removed.staff, about the first of them; its booking names the purchase's child, else its client.
    def self.tell_staff!(subscription, seats)
      return if seats.empty?

      provider = Provider.find(subscription.provider_id)
      slots = seats.map(&:last).sort_by(&:starts_at)
      owner = provider.gym_users.find_by(is_owner: true)
      told = slots.group_by { ProviderApp::SessionCoachPush.coach_of(_1, provider) }
      told[owner] = slots
      Notify.many!(told.filter_map do |user, theirs|
        next if user.nil? || user.status == "removed"

        first = theirs.first
        # A2: the owner gets the whole list, so a coach's own part is never forwarded to them as well.
        { type: "session.client_removed.staff", channels: %w[in_app push], to: { type: "provider", id: user.id },
          refs: { bookingId: booking_of(subscription, seats, first).id },
          facts: { startsAt: first.starts_at.utc.iso8601(3), slotIds: theirs.map(&:id), count: theirs.size },
          **(owner && user.id != owner.id ? { known_to: [ owner.id ] } : {}) }
      end)
    end

    # The session's booking on this purchase: the one for the purchase's own person (its child, or the client) first.
    def self.booking_of(subscription, seats, slot)
      mine = seats.select { |_, s| s.id == slot.id }.map(&:first)
      mine.find { _1.child_id == subscription.child_id } || mine.first
    end
    private_class_method :booked, :lock_upcoming, :free, :tell_staff!, :booking_of
  end
end
