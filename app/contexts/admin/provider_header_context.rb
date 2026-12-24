# Query shape: two plain queries by the place's id, owner decision 2026-12-24 (D2 in
# docs/superpowers/plans/2026-12-24-admin-provider-tabs-data.md): (1) this month's paid subscription payments of the place,
# net of refunds (subscriptions_training_provider_idx, payments_subscription_unique, payment_refunds_payment_idx); (2) its
# visible reviews (training_reviews_provider_status_idx) and, in the same query, its visible branch ratings
# (branch_reviews_provider_status_idx; owner decision A 2026-12-24: the score clients see, Admin::AcademyScore).
# No table read whole. Locks: none (reads only).
module Admin
  # The numbers at the top of a provider's page: this month's money and payments, and the rating.
  class ProviderHeaderContext < ApplicationContext
    Loaded = Data.define(:month_piastres, :month_payments, :rating, :reviews)

    MONTH_SQL = <<~SQL.freeze
      SELECT count(*) AS payments, COALESCE(SUM(p.amount_piastres - COALESCE(r.refunded, 0)), 0) AS gross
      FROM subscriptions s
      JOIN payments p ON p.subscription_id = s.id AND p.purpose = 'subscription' AND p.status = 'paid' AND p.refund_needed_at IS NULL
           AND p.paid_at >= :from AND p.paid_at <= :to
      LEFT JOIN LATERAL (SELECT SUM(x.amount_piastres) AS refunded FROM payment_refunds x WHERE x.payment_id = p.id) r ON true
      WHERE s.provider_id = :provider_id AND s.partner_type = 'training'
    SQL

    RATING_SQL = <<~SQL.freeze
      SELECT count(*) AS reviews, avg(rating) AS coaches,
             (SELECT avg(b.rating) FROM branch_reviews b WHERE b.provider_id = :provider_id AND b.status = 'visible') AS branches
      FROM training_reviews WHERE provider_id = :provider_id AND status = 'visible'
    SQL

    def self.load(provider_id:, now: Time.current)
      month = rows(MONTH_SQL, provider_id: provider_id, from: now.in_time_zone(PromoCode::TIME_ZONE).beginning_of_month, to: now).first
      rating = rows(RATING_SQL, provider_id: provider_id).first
      Loaded.new(month_piastres: month["gross"].to_i, month_payments: month["payments"].to_i,
                 rating: AcademyScore.call(rating["coaches"]&.to_f, rating["branches"]&.to_f),
                 reviews: rating["reviews"].to_i)
    end
  end
end
