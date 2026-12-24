module Admin
  # CoachNa's business-wide money picture (Milestone 37): income and the commission CoachNa earned, by nutrition
  # coach (with what is owed to each) and by training provider — read-only, from PAID subscription payments only.
  # Mirrors the M24 coach-earnings math (CoachApp::Earnings): gross = payments.amount_piastres,
  # commission = the subscription's commission_piastres snapshot, net = gross - commission. A
  # subscription with N paid payments contributes its commission N times (same payment rows as M24).
  # A payment flagged refund_needed (paid, but nothing could start) is not income.
  # Refunds come out: a partly refunded payment's gross and commission scale to the part kept.
  # Training payouts are on hold, so a provider's share is never counted as owed.
  # Admin::OverviewStats takes this month's numbers from the same `payments` and `shares`, so the pages agree.
  module MoneyOverview
    CoachRow = Data.define(:coach_id, :coach_name, :gross_piastres, :commission_piastres,
                           :net_piastres, :subscription_count)
    ProviderRow = Data.define(:provider_id, :provider_name, :provider_kind, :gross_piastres, :commission_piastres,
                              :net_piastres, :subscription_count)
    # `net` is everyone's share: what is owed to nutrition coaches plus the training share kept on hold.
    Totals = Data.define(:gross_piastres, :commission_piastres, :net_piastres, :owed_piastres, :training_net_piastres,
                         :coach_count, :provider_count, :subscription_count)
    Overview = Data.define(:totals, :coaches, :providers)

    # `range` (half open, e.g. a Cairo month): only payments paid then, read one by one (period_shares). nil: every payment.
    def self.call(range: nil)
      nutrition, training = (range ? period_shares(range) : shares(payments)).partition { _1[:coach_id] }
      training += group_shares(range)
      coaches = rows(nutrition, :coach_id) do |share, sums|
        CoachRow.new(coach_id: share[:coach_id], coach_name: share[:coach_name], **sums)
      end
      providers = rows(training, :provider_id) do |share, sums|
        ProviderRow.new(provider_id: share[:provider_id], provider_name: share[:provider_name], provider_kind: share[:provider_kind], **sums)
      end

      all = coaches + providers
      totals = Totals.new(
        gross_piastres: all.sum(&:gross_piastres),
        commission_piastres: all.sum(&:commission_piastres),
        net_piastres: all.sum(&:net_piastres),
        owed_piastres: coaches.sum(&:net_piastres),
        training_net_piastres: providers.sum(&:net_piastres),
        coach_count: coaches.size,
        provider_count: providers.size,
        subscription_count: all.sum(&:subscription_count),
      )

      Overview.new(totals: totals, coaches: coaches, providers: providers)
    end

    # The payments that count as income.
    def self.payments = Payment.where(purpose: "subscription", status: "paid", refund_needed_at: nil)

    # Each payment net of its refunds (Payment.net_of_refunds): { gross:, commission:, coach_id:, ... }.
    def self.shares(scope)
      refunded = ::PaymentRefund.group(:payment_id).select("payment_id, SUM(amount_piastres) AS refunded_piastres")
      scope.left_joins(subscription: :coach)
           .joins("LEFT JOIN providers ON providers.id = subscriptions.provider_id")
           .joins("LEFT JOIN (#{refunded.to_sql}) refunds ON refunds.payment_id = payments.id")
           .pluck(Arel.sql("coaches.id"), Arel.sql("coaches.full_name"), Arel.sql("providers.id"), Arel.sql("providers.name"),
                  Arel.sql("providers.kind"), Arel.sql("payments.amount_piastres"),
                  Arel.sql("COALESCE(subscriptions.commission_piastres, 0)"), Arel.sql("COALESCE(refunds.refunded_piastres, 0)"))
           .map do |coach_id, coach_name, provider_id, provider_name, provider_kind, amount, commission, refunded_sum|
        gross, kept = Payment.net_of_refunds(gross: amount, commission: commission, amount: amount, refunded: refunded_sum.to_i)
        { coach_id: coach_id, coach_name: coach_name, provider_id: provider_id, provider_name: provider_name,
          provider_kind: provider_kind, gross: gross, commission: kept }
      end
    end

    # Query shape for a period, owner decision A 2026-12-24 (https://claude.ai/artifact/HLbwWm3UeCNhx8xAhpcAti): the period's
    # paid payments by payments_paid_at_idx, each one's subscription, coach, place and refunds looked up by id (LATERAL …
    # OFFSET 0, as Admin::OverviewContext), so no table is read whole; 0.15 s for a month of 19,600 payments on large data.
    # The same numbers as `shares(payments.where(paid_at: range))` (test/services/admin/money_overview_period_test.rb).
    PERIOD_SQL = <<~SQL.freeze
      SELECT c.id AS coach_id, c.full_name AS coach_name, pr.id AS provider_id, pr.name AS provider_name, pr.kind AS provider_kind,
             p.amount_piastres, COALESCE(s.commission_piastres, 0) AS commission, COALESCE(r.refunded, 0) AS refunded
      FROM payments p
      LEFT JOIN LATERAL (SELECT x.coach_id, x.provider_id, x.commission_piastres FROM subscriptions x
                         WHERE x.id = p.subscription_id OFFSET 0) s ON true
      LEFT JOIN LATERAL (SELECT x.id, x.full_name FROM coaches x WHERE x.id = s.coach_id OFFSET 0) c ON true
      LEFT JOIN LATERAL (SELECT x.id, x.name, x.kind FROM providers x WHERE x.id = s.provider_id OFFSET 0) pr ON true
      LEFT JOIN LATERAL (SELECT SUM(x.amount_piastres) AS refunded FROM payment_refunds x WHERE x.payment_id = p.id) r ON true
      WHERE p.purpose = 'subscription' AND p.status = 'paid' AND p.refund_needed_at IS NULL
        AND p.paid_at >= :from AND p.paid_at < :to
    SQL

    def self.period_shares(range)
      sql = ActiveRecord::Base.sanitize_sql_array([ PERIOD_SQL, { from: range.begin, to: range.end } ])
      ActiveRecord::Base.connection.select_all(sql, "MoneyOverview").map do |r|
        amount = r["amount_piastres"].to_i
        gross, kept = Payment.net_of_refunds(gross: amount, commission: r["commission"].to_i, amount: amount, refunded: r["refunded"].to_i)
        { coach_id: r["coach_id"], coach_name: r["coach_name"], provider_id: r["provider_id"], provider_name: r["provider_name"],
          provider_kind: r["provider_kind"], gross: gross, commission: kept }
      end
    end

    # Group booking (Node migration 0135): each person a paid group payment paid for, as one share of that payment with its
    # subscription's commission; a share waiting for a refund is not income. A share refunded in part (the sessions not
    # attended, say) counts what the place kept, its commission scaled like an ordinary partial refund (Payment.net_of_refunds);
    # one refunded whole is left out. Person by person: a group payment is refunded one share at a time (Node 0138).
    # `range`: only payments paid then. By payments_group_purchase_idx and group_purchase_people's group index.
    GROUP_SQL = <<~SQL.freeze
      SELECT pr.id AS provider_id, pr.name AS provider_name, pr.kind AS provider_kind, gp.share_piastres AS gross,
             COALESCE(s.commission_piastres, 0) AS commission, gp.refunded_piastres AS refunded
      FROM payments pay
      JOIN group_purchases g ON g.id = pay.group_purchase_id
      JOIN group_purchase_people gp ON gp.group_purchase_id = g.id AND gp.payer = 'buyer' AND gp.refund_needed_at IS NULL
        AND gp.refunded_piastres < gp.share_piastres
      JOIN providers pr ON pr.id = g.provider_id
      LEFT JOIN subscriptions s ON s.id = gp.subscription_id
      WHERE pay.purpose = 'group' AND pay.status IN ('paid', 'refunded') AND pay.refund_needed_at IS NULL
        AND (CAST(:from AS timestamptz) IS NULL OR pay.paid_at >= :from) AND (CAST(:to AS timestamptz) IS NULL OR pay.paid_at < :to)
    SQL

    def self.group_shares(range = nil)
      sql = ActiveRecord::Base.sanitize_sql_array([ GROUP_SQL, { from: range&.begin, to: range&.end } ])
      ActiveRecord::Base.connection.select_all(sql, "MoneyOverview").map do |r|
        share = r["gross"].to_i
        gross, commission = Payment.net_of_refunds(gross: share, commission: r["commission"].to_i, amount: share, refunded: r["refunded"].to_i)
        { coach_id: nil, coach_name: nil, provider_id: r["provider_id"], provider_name: r["provider_name"], provider_kind: r["provider_kind"],
          gross: gross, commission: commission }
      end
    end

    # One row per partner, the biggest income first.
    def self.rows(shares, key)
      shares.group_by { _1[key] }.map { |_, theirs|
        gross = theirs.sum { _1[:gross] }
        commission = theirs.sum { _1[:commission] }
        yield theirs.first, { gross_piastres: gross, commission_piastres: commission, net_piastres: gross - commission,
                              subscription_count: theirs.size }
      }.sort_by { |row| -row.gross_piastres }
    end
    private_class_method :rows
  end
end
