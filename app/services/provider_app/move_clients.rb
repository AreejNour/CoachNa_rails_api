module ProviderApp
  # What a new time means for each person in the session. Someone who can come is moved with it. Someone whose
  # package ends before then, or who already has a session then, leaves it: a booked person gets the session
  # back (CancelSettlement: the package, with at least 7 more days, or a refund review), a person still paying
  # has the seat released. A payment already on its way is settled by the Node API when it lands (a released
  # seat of a moved session is never given back, see seat-hold.ts).
  module MoveClients
    HOLDING = %w[booked pending_payment].freeze

    # One person: `why` is nil when they move. `outcome` is what a booked person got back. `single`: they bought this
    # session alone, so leaving it gives the money back, not a session.
    Person = Struct.new(:booking, :why, :outcome, :single, keyword_init: true) do
      def moved? = why.nil?
      def paying? = booking.status == "pending_payment" || (booking.status == "cancelled" && booking.cancelled_by.nil?)
    end

    module_function

    def bookings(slot) = slot.bookings.where(status: HOLDING).includes(:client, :child).order(:created_at, :id)

    # Who could come to a time, changing nothing.
    def look(slot, starts_at, ends_at)
      list = bookings(slot).to_a
      subs = Subscription.where(id: list.map(&:subscription_id)).index_by(&:id)
      list.map do |booking|
        sub = subs[booking.subscription_id]
        Person.new(booking: booking, why: problem(booking, sub, starts_at, ends_at), single: !sub.nil? && sub.provider_package_id.nil?)
      end
    end

    # nil, "package_ends" or "busy".
    def problem(booking, sub, starts_at, ends_at)
      return "package_ends" if sub&.provider_package_id && starts_at > sub.ends_at

      other = Booking.joins(:slot).where(client_id: booking.client_id, child_id: booking.child_id, status: HOLDING)
                     .where.not(slot_id: booking.slot_id).where(session_slots: { status: "open" })
                     .where("session_slots.starts_at < ? AND session_slots.ends_at > ?", ends_at, starts_at)
      "busy" if other.exists?
    end

    # A single session's purchase ends with its session, so it follows the session to a new time: otherwise it
    # would count as over while the client still has to come. Packages keep their own end.
    def extend_single!(subscription_ids, ends_at)
      Subscription.where(id: subscription_ids, partner_type: "training", provider_package_id: nil).order(:id).lock.each do |sub|
        sub.ends_at = ends_at
        sub.status = "active" if sub.status == "ended" && ends_at > Time.current
        sub.save!
      end
    end

    # Inside the move's transaction, with the slot locked and still at its old time. `was` is what the session
    # was: the client's app keeps showing that to whoever left it.
    def settle!(slot, starts_at, ends_at, was:, now:)
      look(slot, starts_at, ends_at).each do |person|
        next if person.moved?

        booking = person.booking.lock!
        if booking.status == "booked"
          booking.update!(status: "cancelled", cancelled_by: "staff", cancelled_at: now, left_session: was)
          person.outcome = ProviderApp::CancelSettlement.settle(booking, now)
        else
          booking.update!(status: "cancelled")
        end
        slot.update!(booked_count: [ slot.booked_count - 1, 0 ].max)
      end
    end
  end
end
