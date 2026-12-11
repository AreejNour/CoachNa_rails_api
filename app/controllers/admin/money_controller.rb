module Admin
  # Read-only money overview (M37): CoachNa-wide income/commission/owed totals + a per-coach breakdown.
  class MoneyController < BaseController
    def index
      @overview = MoneyOverview.call
      @refund_needed = Payment.where.not(refund_needed_at: nil).includes(:subscription, :refunds).order(refund_needed_at: :desc).to_a
      clients = Client.where(id: @refund_needed.map(&:client_id)).index_by(&:id)
      providers = Provider.where(id: @refund_needed.filter_map { _1.subscription&.provider_id }).index_by(&:id)
      @refund_clients = clients
      @refund_providers = providers
      # Why a payment needs a refund: the cancelled session it was booked for (none = paid after the seat was gone).
      @cancelled_slots = SessionSlot.where(status: "cancelled")
                                    .joins(:bookings).where(bookings: { subscription_id: @refund_needed.filter_map(&:subscription_id) })
                                    .where("bookings.status = 'booked' OR bookings.cancelled_by = 'staff'")
                                    .select("session_slots.*, bookings.subscription_id AS booked_subscription_id")
                                    .index_by(&:booked_subscription_id)
      # A client who cancelled their own private session (the slot may stay open): found through the booking.
      @client_cancelled = Booking.where(cancelled_by: "client", subscription_id: @refund_needed.filter_map(&:subscription_id))
                                 .distinct.pluck(:subscription_id).to_set
    end
  end
end
