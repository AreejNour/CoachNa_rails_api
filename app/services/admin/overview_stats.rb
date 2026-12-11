module Admin
  # The admin home page's numbers: what is waiting for the team, how this Cairo calendar month is
  # going, the latest waiting support tickets and who is waiting for approval.
  #
  # Revenue follows the Money page (Admin::MoneyOverview): PAID subscription payments, net of their
  # refunds (Payment.net_of_refunds), here limited to payments whose paid_at falls this month.
  # "Started this month" counts active subscriptions whose starts_at falls this month.
  module OverviewStats
    Month = Data.define(:starts_at, :revenue_piastres, :commission_piastres, :active_subscriptions,
                        :started_this_month, :new_clients, :approved_coaches, :approved_providers)
    Waiting = Data.define(:kind, :record, :submitted_at)
    Result = Data.define(:attention, :month, :latest_tickets, :waiting) do
      def attention_total = attention.values.sum
    end

    LIST_SIZE = 5

    # `attention` lets a caller pass counts it already has (the sidebar badges' memoised hash).
    def self.call(now: Time.current, attention: nil)
      Result.new(attention: attention || attention_counts, month: month(now),
                 latest_tickets: latest_tickets, waiting: waiting)
    end

    # Items in each queue: { coaches:, providers:, reviews:, support: }.
    def self.attention_counts
      {
        coaches: Coach.where(status: "pending_review").count,
        providers: Provider.where(status: "pending_review").count,
        reviews: CoachReview.where(status: "pending").count,
        support: SupportTicket.where(status: SupportTicket::NEEDS_ATTENTION).count
      }
    end

    def self.month(now)
      start = now.in_time_zone(PromoCode::TIME_ZONE).beginning_of_month
      range = start..now
      revenue, commission = revenue(range)
      Month.new(
        starts_at: start,
        revenue_piastres: revenue,
        commission_piastres: commission,
        active_subscriptions: Subscription.where(status: "active").count,
        started_this_month: Subscription.where(status: "active", starts_at: range).count,
        new_clients: Client.where(created_at: range).count,
        approved_coaches: Coach.where(status: "approved").count,
        approved_providers: Provider.where(status: "approved").count
      )
    end

    # [gross, commission] of this month's paid subscription payments, each net of its refunds.
    def self.revenue(range)
      refunded = ::PaymentRefund.group(:payment_id).select("payment_id, SUM(amount_piastres) AS refunded_piastres")
      rows = Payment.where(purpose: "subscription", status: "paid", paid_at: range, refund_needed_at: nil)
                    .left_joins(:subscription)
                    .joins("LEFT JOIN (#{refunded.to_sql}) refunds ON refunds.payment_id = payments.id")
                    .pluck(Arel.sql("payments.amount_piastres"),
                           Arel.sql("COALESCE(subscriptions.commission_piastres, 0)"),
                           Arel.sql("COALESCE(refunds.refunded_piastres, 0)"))
      shares = rows.map do |amount, commission, refunded_sum|
        Payment.net_of_refunds(gross: amount, commission: commission, amount: amount, refunded: refunded_sum.to_i)
      end
      [ shares.sum(&:first), shares.sum(&:last) ]
    end

    def self.latest_tickets
      SupportTicket.where(status: SupportTicket::NEEDS_ATTENTION).order(last_activity_at: :desc).limit(LIST_SIZE).to_a
    end

    # Pending coaches and providers, oldest submission (profile_submitted_at, else created_at) first.
    def self.waiting
      submitted = Arel.sql("COALESCE(profile_submitted_at, created_at)")
      coaches = Coach.where(status: "pending_review").order(submitted).limit(LIST_SIZE)
                     .map { |c| Waiting.new(kind: :coach, record: c, submitted_at: c.profile_submitted_at || c.created_at) }
      providers = Provider.where(status: "pending_review").order(submitted).limit(LIST_SIZE)
                          .map { |p| Waiting.new(kind: :provider, record: p, submitted_at: p.profile_submitted_at || p.created_at) }
      (coaches + providers).sort_by(&:submitted_at).first(LIST_SIZE)
    end

    private_class_method :month, :revenue, :latest_tickets, :waiting
  end
end
