module Admin
  # Money overview (M37): CoachNa-wide income/commission/owed totals, a per-coach breakdown, and the
  # payments someone has to look at (refund needed, possible double payment).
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
      load_possible_doubles
    end

    # The admin checked: the client really meant to buy both. Repeating it changes nothing.
    def not_double
      Payment.find(params[:payment_id]).update!(possible_double_of: nil)
      redirect_to admin_money_path, notice: "Marked as two separate purchases."
    end

    private

    def load_possible_doubles
      @possible_doubles = Payment.possible_doubles.includes(:subscription, double_of: :subscription).order(paid_at: :desc).to_a
      @double_clients = Client.where(id: @possible_doubles.map(&:client_id)).index_by(&:id)
      @double_providers = Provider.where(id: @possible_doubles.filter_map { _1.subscription&.provider_id }).index_by(&:id)
    end
  end
end
