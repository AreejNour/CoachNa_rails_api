module Admin
  # Money overview (M37): CoachNa-wide income/commission/owed totals, breakdowns by nutrition coach and by
  # training provider, and the payments someone has to look at (refund needed, possible double payment).
  class MoneyController < BaseController
    def index
      @overview = MoneyOverview.call
      @refund_needed = Payment.where.not(refund_needed_at: nil).includes(:refunds, subscription: :coach).order(refund_needed_at: :desc).to_a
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
      # The coach changed the session: it didn't suit them, or they gave it back. Only while that is the last thing that happened to it.
      @left = Booking.where(subscription_id: @refund_needed.filter_map(&:subscription_id)).order(:created_at, :id)
                     .index_by(&:subscription_id).transform_values(&:left_session).compact
      @refund_reasons = @refund_needed.to_h { [ _1.id, refund_reason(_1) ] }
      @group_refunds = GroupShareRefunds.call
      load_possible_doubles
    end

    # The admin checked: the client really meant to buy both. Repeating it changes nothing.
    def not_double
      Payment.find(params[:payment_id]).update!(possible_double_of: nil)
      redirect_to admin_money_path, notice: "Marked as two separate purchases."
    end

    private

    # Why the money goes back, and what the Refund form suggests: { text:, note:, form: }.
    def refund_reason(payment)
      sub = payment.subscription
      slot = @cancelled_slots[payment.subscription_id]
      if sub && @refund_providers[sub.provider_id]&.status == "deleted"
        { text: "The #{@refund_providers[sub.provider_id].kind == 'trainer' ? 'private coach' : 'academy'} deleted their account", form: "Account deleted" }
      elsif (left = @left[payment.subscription_id]) && sub && !sub.provider_package_id
        { text: left["returned"] ? "The coach changed the session and the client gave it back" : "The coach moved the session to a time the client couldn't come",
          form: "Session changed by the coach" }
      elsif slot
        { text: "Session cancelled by #{slot.cancelled_by_admin ? 'admin' : 'coach'}", note: slot.cancel_reason.presence, form: "Session cancelled" }
      elsif @client_cancelled.include?(payment.subscription_id)
        { text: "Session cancelled by client", form: "Session cancelled" }
      elsif sub.nil? || sub.partner_type == "training"
        sub&.provider_package_id ? { text: "Paid after the package was closed", form: "Paid late" } : { text: "Paid after the seat was gone", form: "Paid after the seat was gone" }
      elsif Subscription.where(client_id: sub.client_id, partner_type: sub.partner_type, status: [ *Subscription::RUNNING_STATUSES, "ended" ])
                        .where.not(id: sub.id).where("created_at >= ?", sub.created_at).exists?
        { text: "The client already had another #{sub.partner_type == 'gym' ? 'membership' : "coach's plan"} when it was paid", form: "Paid late, after another subscription" }
      else
        { text: "Paid after the subscription was closed", form: "Paid late" }
      end
    end

    def load_possible_doubles
      @possible_doubles = Payment.possible_doubles.includes(:subscription, double_of: :subscription).order(paid_at: :desc).to_a
      @double_clients = Client.where(id: @possible_doubles.map(&:client_id)).index_by(&:id)
      @double_providers = Provider.where(id: @possible_doubles.filter_map { _1.subscription&.provider_id }).index_by(&:id)
    end
  end
end
