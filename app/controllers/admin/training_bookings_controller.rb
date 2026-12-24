module Admin
  # Bookings bought from academies and private coaches (milestone 7a, owner decisions 2026-12-24).
  class TrainingBookingsController < BaseController
    def index
      @filter = params[:status].presence_in(TrainingBookingsContext::FILTERS.keys)
      @page = TrainingBookingsContext.load(page: [ params[:page].to_i, 1 ].max, filter: @filter)
    end

    # One booking: who, where, its sessions and its payments. By id: subscriptions_pkey, bookings_subscription_idx,
    # payments_subscription_unique, payment_refunds_payment_idx.
    def show
      @booking = Subscription.where(partner_type: "training").includes(:client, :child, :provider_package, :sport,
                                                                         payments: { refunds: :admin_user }).find_by(id: params[:id])
      return head(:not_found) unless @booking

      @provider = Provider.find_by(id: @booking.provider_id)
      @sessions = Booking.where(subscription_id: @booking.id).includes(slot: [ :branch, :coach ]).to_a.sort_by { _1.slot.starts_at }
      # A seat of a group booking is paid by the group's payments, which carry the group's id, not this booking's
      # (group_purchase_people_subscription_idx, payments_group_purchase_idx).
      group_id = GroupPurchasePerson.where(subscription_id: @booking.id).pick(:group_purchase_id)
      @group_payments = group_id ? Payment.where(group_purchase_id: group_id).includes(refunds: :admin_user).to_a : []
    end
  end
end
