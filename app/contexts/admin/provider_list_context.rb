# Query shape: two plain queries for the ids of one page (at most 50), owner decision A 2026-12-24
# (docs/superpowers/plans/2026-12-24-admin-providers-list-data.md): (1) this month's paid subscription payments of those places,
# net of refunds (subscriptions_training_provider_idx, then each payment and refund by id); (2) their visible reviews
# (training_reviews_provider_status_idx) with, in the same query, their visible branch ratings (branch_reviews_provider_status_idx;
# owner decision A 2026-12-24: the score clients see, Admin::AcademyScore). No table read whole. Locks: none (reads only).
module Admin
  # Rating and this month's money for the rows of one Providers list page.
  class ProviderListContext < ApplicationContext
    Row = Data.define(:month_piastres, :month_payments, :rating, :reviews)
    EMPTY = Row.new(month_piastres: 0, month_payments: 0, rating: nil, reviews: 0)

    MONEY_SQL = <<~SQL.freeze
      SELECT s.provider_id, count(*) AS payments, SUM(p.amount_piastres - COALESCE(r.refunded, 0)) AS gross
      FROM subscriptions s
      JOIN LATERAL (SELECT p.id, p.amount_piastres FROM payments p
                    WHERE p.subscription_id = s.id AND p.purpose = 'subscription' AND p.status = 'paid' AND p.refund_needed_at IS NULL
                      AND p.paid_at >= :from AND p.paid_at <= :to OFFSET 0) p ON true
      LEFT JOIN LATERAL (SELECT SUM(x.amount_piastres) AS refunded FROM payment_refunds x WHERE x.payment_id = p.id) r ON true
      WHERE s.provider_id = ANY(CAST(:ids AS uuid[])) AND s.partner_type = 'training'
      GROUP BY s.provider_id
    SQL

    RATING_SQL = <<~SQL.freeze
      WITH coaches AS (
        SELECT provider_id, count(*) AS reviews, avg(rating) AS average
        FROM training_reviews WHERE provider_id = ANY(CAST(:ids AS uuid[])) AND status = 'visible' GROUP BY provider_id
      ), branches AS (
        SELECT provider_id, avg(rating) AS average
        FROM branch_reviews WHERE provider_id = ANY(CAST(:ids AS uuid[])) AND status = 'visible' GROUP BY provider_id
      )
      SELECT c.provider_id, c.reviews, c.average AS coaches, b.average AS branches
      FROM coaches c LEFT JOIN branches b ON b.provider_id = c.provider_id
    SQL

    # { provider_id => Row } for every id (EMPTY when it has neither payments nor reviews). No query for an empty page.
    def self.load(ids:, now: Time.current)
      return {} if ids.empty?

      list = uuid_list(ids)
      money = rows(MONEY_SQL, ids: list, from: now.in_time_zone(PromoCode::TIME_ZONE).beginning_of_month, to: now).index_by { _1["provider_id"] }
      rating = rows(RATING_SQL, ids: list).index_by { _1["provider_id"] }
      ids.to_h do |id|
        m = money[id]
        r = rating[id]
        [ id, Row.new(month_piastres: m ? m["gross"].to_i : 0, month_payments: m ? m["payments"].to_i : 0,
                      rating: r && AcademyScore.call(r["coaches"]&.to_f, r["branches"]&.to_f), reviews: r ? r["reviews"].to_i : 0) ]
      end
    end
  end
end
