module Admin
  # The admin home page's numbers: what is waiting for the team, how this Cairo calendar month is
  # going, the latest waiting support tickets and who is waiting for approval.
  #
  # Revenue is the Money page's (Admin::MoneyOverview: the same payments, net of their refunds), here
  # limited to payments whose paid_at falls this month.
  # Active subscriptions are those still inside their time (Subscription.not_over).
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
    # `revenue` lets a caller pass [gross, commission] it already worked out (Admin::OverviewDto, same rows, same result).
    def self.call(now: Time.current, attention: nil, revenue: nil)
      Result.new(attention: attention || attention_counts, month: month(now, revenue),
                 latest_tickets: latest_tickets, waiting: waiting)
    end

    # Items in each queue: { coaches:, providers:, coach_approvals:, reviews:, support:, reports: }.
    def self.attention_counts
      {
        coaches: Coach.where(status: "pending_review").count,
        providers: Provider.where(status: "pending_review").count,
        coach_approvals: Admin::CoachApprovalQueue.count,
        reviews: CoachReview.where(status: "pending").count,
        support: SupportTicket.where(status: SupportTicket::NEEDS_ATTENTION).count,
        reports: ContentReport.open.count
      }
    end

    def self.month(now, known_revenue = nil)
      start = now.in_time_zone(PromoCode::TIME_ZONE).beginning_of_month
      range = start..now
      revenue, commission = known_revenue || revenue(range)
      Month.new(
        starts_at: start,
        revenue_piastres: revenue,
        commission_piastres: commission,
        active_subscriptions: Subscription.where(status: "active").not_over(now).count,
        started_this_month: Subscription.where(status: "active", starts_at: range).not_over(now).count,
        new_clients: Client.where(created_at: range).count,
        approved_coaches: Coach.where(status: "approved").count,
        approved_providers: Provider.where(status: "approved").count
      )
    end

    # [gross, commission] of this month's paid subscription payments, each net of its refunds.
    def self.revenue(range)
      shares = MoneyOverview.shares(MoneyOverview.payments.where(paid_at: range)) + MoneyOverview.group_shares(range)
      [ shares.sum { _1[:gross] }, shares.sum { _1[:commission] } ]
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
