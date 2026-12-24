# Query shape: six plain queries, owner decisions 2026-12-24 (docs/superpowers/plans/2026-12-24-admin-overview-data.md):
#   D1 = A: (1) the paid subscription payments from the read's start, one row each, every subscription, place and refund looked
#           up by id (LATERAL … OFFSET 0, so no table is read whole); (2) the group payments of the same range; (3) last month's
#           total up to the same moment. By payments_paid_at_idx. No "This year" read.
#   D2: (4) today's counts, by session_slots_starts_at_idx; (5) the next open sessions today, by session_slots_open_start_idx.
#   D3: (6) the oldest item of three queues; support waits by last activity (support_tickets_status_activity_idx),
#       providers by providers_pending_idx.
#   D4: no search box. Locks: none (reads only). No parallel queries.
module Admin
  # The admin home page's new numbers: money per day, last month's total, today's sessions and how long queues have waited.
  class OverviewContext < ApplicationContext
    Loaded = Data.define(:payments, :group_payments, :last_month_piastres, :today, :next_sessions, :oldest)

    PAYMENTS_SQL = <<~SQL.freeze
      SELECT p.paid_at, p.amount_piastres, COALESCE(s.commission_piastres, 0) AS commission_piastres,
             COALESCE(r.refunded, 0) AS refunded_piastres, s.provider_id, s.provider_name
      FROM payments p
      LEFT JOIN LATERAL (
        SELECT sub.commission_piastres, pr.id AS provider_id, pr.name AS provider_name
        FROM subscriptions sub LEFT JOIN providers pr ON pr.id = sub.provider_id
        WHERE sub.id = p.subscription_id OFFSET 0) s ON true
      LEFT JOIN LATERAL (SELECT SUM(x.amount_piastres) AS refunded FROM payment_refunds x WHERE x.payment_id = p.id) r ON true
      WHERE p.purpose = 'subscription' AND p.status = 'paid' AND p.refund_needed_at IS NULL
        AND p.paid_at >= :from AND p.paid_at <= :to
    SQL

    # Admin::MoneyOverview::GROUP_SQL with each payment's paid_at: one row per person a paid group payment paid for.
    GROUP_SQL = <<~SQL.freeze
      SELECT pay.paid_at, gp.share_piastres AS gross, COALESCE(s.commission_piastres, 0) AS commission, gp.refunded_piastres AS refunded,
             pr.id AS provider_id, pr.name AS provider_name
      FROM payments pay
      JOIN group_purchases g ON g.id = pay.group_purchase_id
      JOIN group_purchase_people gp ON gp.group_purchase_id = g.id AND gp.payer = 'buyer' AND gp.refund_needed_at IS NULL
        AND gp.refunded_piastres < gp.share_piastres
      JOIN providers pr ON pr.id = g.provider_id
      LEFT JOIN subscriptions s ON s.id = gp.subscription_id
      WHERE pay.purpose = 'group' AND pay.status IN ('paid', 'refunded') AND pay.refund_needed_at IS NULL
        AND pay.paid_at >= :from AND pay.paid_at <= :to
    SQL

    # What was paid last month up to the same moment, net of refunds, subscription and group payments together.
    LAST_MONTH_SQL = <<~SQL.freeze
      SELECT
        (SELECT COALESCE(SUM(p.amount_piastres - COALESCE(r.refunded, 0)), 0)
         FROM payments p
         LEFT JOIN LATERAL (SELECT SUM(x.amount_piastres) AS refunded FROM payment_refunds x WHERE x.payment_id = p.id) r ON true
         WHERE p.purpose = 'subscription' AND p.status = 'paid' AND p.refund_needed_at IS NULL
           AND p.paid_at >= :from AND p.paid_at <= :to)
        +
        (SELECT COALESCE(SUM(gp.share_piastres - gp.refunded_piastres), 0)
         FROM payments pay
         JOIN group_purchase_people gp ON gp.group_purchase_id = pay.group_purchase_id AND gp.payer = 'buyer'
              AND gp.refund_needed_at IS NULL AND gp.refunded_piastres < gp.share_piastres
         WHERE pay.purpose = 'group' AND pay.status IN ('paid', 'refunded') AND pay.refund_needed_at IS NULL
           AND pay.paid_at >= :from AND pay.paid_at <= :to) AS piastres
    SQL

    TODAY_SQL = <<~SQL.freeze
      SELECT count(*) FILTER (WHERE status <> 'cancelled') AS sessions,
             COALESCE(SUM(booked_count) FILTER (WHERE status <> 'cancelled'), 0) AS seats,
             count(*) FILTER (WHERE status = 'cancelled') AS cancelled
      FROM session_slots WHERE starts_at >= :from AND starts_at < :to
    SQL

    NEXT_SQL = <<~SQL.freeze
      SELECT s.id, s.starts_at, s.booked_count, s.capacity, p.id AS provider_id, p.name AS provider_name,
             b.name AS branch_name, c.name AS coach_name
      FROM session_slots s
      JOIN providers p ON p.id = s.provider_id
      LEFT JOIN branches b ON b.id = s.branch_id
      LEFT JOIN gym_users c ON c.id = s.coach_id
      WHERE s.status = 'open' AND s.starts_at >= :from AND s.starts_at < :to
      ORDER BY s.starts_at LIMIT :limit
    SQL

    OLDEST_SQL = <<~SQL.freeze
      SELECT (SELECT min(COALESCE(profile_submitted_at, created_at)) FROM providers WHERE status = 'pending_review') AS providers,
             (SELECT min(last_activity_at) FROM support_tickets WHERE status IN ('open', 'in_progress')) AS support,
             (SELECT min(approval_waiting_since) FROM gym_users WHERE approval_status = 'waiting') AS coach_approvals
    SQL

    NEXT_LIMIT = 4

    class << self
      # `from`: the first moment the money rows are needed (the month's start, or 7 days back when that is earlier).
      def load(now:, from:, month_start:)
        Loaded.new(
          payments: rows(PAYMENTS_SQL, from: from, to: now),
          group_payments: rows(GROUP_SQL, from: from, to: now),
          last_month_piastres: last_month(now, month_start),
          today: rows(TODAY_SQL, from: now.beginning_of_day, to: now.beginning_of_day + 1.day).first,
          next_sessions: rows(NEXT_SQL, from: now, to: now.beginning_of_day + 1.day, limit: NEXT_LIMIT),
          oldest: rows(OLDEST_SQL).first
        )
      end

      private

      # Last month from its first day up to the same moment of the month as now (shorter months stop at their end).
      def last_month(now, month_start)
        start = month_start - 1.month
        to = [ now - 1.month, month_start ].min
        rows(LAST_MONTH_SQL, from: start, to: to).first["piastres"].to_i
      end
    end
  end
end
