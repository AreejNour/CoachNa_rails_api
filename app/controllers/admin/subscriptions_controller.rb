module Admin
  # Subscriptions overview (M36): a searchable, status-filterable list and a detail page.
  class SubscriptionsController < BaseController
    # Lifecycle statuses, mirroring coaches_api/src/db/schema/subscriptions.ts. Drives the filter.
    STATUSES = %w[checkout_open pending_payment awaiting_questionnaire awaiting_plan active ended cancelled
                  payment_failed].freeze
    # The status filter: lifecycle statuses plus "partly refunded" (a payment with some money given back).
    FILTERS = (STATUSES + [ Subscription::PARTLY_REFUNDED ]).freeze

    def index
      @q = params[:q]
      @status = params[:status].presence_in(FILTERS)
      @subscriptions = Subscription.coaches_only
                                   .includes(:client, :coach, :coach_package, :promo_code)
                                   .for_status(@status)
                                   .search(@q)
                                   .order(created_at: :desc)
    end

    def show
      @subscription = Subscription.coaches_only.includes(:client, :coach, :coach_package, :promo_code, payments: { refunds: :admin_user })
                                  .find(params[:id])
    end
  end
end
