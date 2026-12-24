# Query shape: one query each. The list reads group_purchases by group_purchases_created_idx (newest first, at most 200),
# its buyer and place by primary key and its people by group_purchase_people_position_unique; one group by its primary key.
# Locks: none, a read. 2026-12-24.
module Admin
  # Group purchases (Node migration 0135): one buyer booked 2-5 people into the same sessions.
  class GroupPurchasesContext < ApplicationContext
    STATUSES = %w[holding buyer_paid done released].freeze
    LIMIT = 200

    LIST_SQL = <<~SQL.freeze
      WITH g AS (
        SELECT * FROM group_purchases
        WHERE (CAST(:status AS text) IS NULL OR status = :status)
        ORDER BY created_at DESC LIMIT #{LIMIT}
      )
      SELECT g.id, g.pay_mode, g.status, g.total_piastres, g.created_at,
             b.id AS buyer_id, b.full_name AS buyer_name, pr.name AS place,
             (SELECT count(*) FROM group_purchase_people p WHERE p.group_purchase_id = g.id) AS people,
             (SELECT count(*) FROM group_purchase_people p WHERE p.group_purchase_id = g.id AND p.refund_needed_at IS NOT NULL) AS refunds
      FROM g JOIN clients b ON b.id = g.buyer_client_id JOIN providers pr ON pr.id = g.provider_id
      ORDER BY g.created_at DESC
    SQL

    SHOW_SQL = <<~SQL.freeze
      WITH g AS (SELECT * FROM group_purchases WHERE id = :id)
      SELECT
        COALESCE((SELECT to_jsonb(x) FROM (
           SELECT g.id, g.pay_mode, g.status, g.total_piastres, g.created_at, g.language,
                  b.id AS buyer_id, b.full_name AS buyer_name, b.phone AS buyer_phone, pr.id AS provider_id, pr.name AS place,
                  pk.name AS package_name,
                  (SELECT to_jsonb(pay) FROM (SELECT id, status, amount_piastres, paid_at, failure_reason FROM payments
                     WHERE group_purchase_id = g.id AND purpose = 'group') pay) AS payment
           FROM g JOIN clients b ON b.id = g.buyer_client_id JOIN providers pr ON pr.id = g.provider_id
           LEFT JOIN provider_packages pk ON pk.id = g.provider_package_id) x), 'null'::jsonb) AS group,
        (SELECT COALESCE(jsonb_agg(to_jsonb(p) ORDER BY p.position), '[]') FROM (
           SELECT gp.position, gp.kind, gp.client_id, gp.subscription_id, gp.payer, gp.share_piastres, gp.link_expires_at,
                  gp.refund_needed_at, COALESCE(NULLIF(gp.full_name, ''), k.first_name, c.full_name) AS name,
                  gp.phone, gp.email, c.password_hash IS NULL AS quiet, s.status AS subscription_status,
                  pay.status AS payment_status,
                  -- Booked in a session still on (one the coach cancelled is not counted).
                  (SELECT count(*) FROM bookings bk JOIN session_slots ss ON ss.id = bk.slot_id
                   WHERE bk.subscription_id = gp.subscription_id AND bk.status = 'booked' AND ss.status <> 'cancelled') AS booked,
                  (SELECT count(*) FROM bookings bk WHERE bk.subscription_id = gp.subscription_id AND bk.status = 'pending_payment') AS held
           FROM group_purchase_people gp
           JOIN clients c ON c.id = gp.client_id
           LEFT JOIN client_children k ON k.id = gp.child_id
           LEFT JOIN subscriptions s ON s.id = gp.subscription_id
           LEFT JOIN payments pay ON pay.id = gp.payment_id
           WHERE gp.group_purchase_id = (SELECT id FROM g)) p) AS people
    SQL

    class << self
      def list(status:) = rows(LIST_SQL, status: status.presence_in(STATUSES))

      # The group and its people, or nil.
      def show(id)
        found = uuid(id) && row(SHOW_SQL, id: uuid(id))
        found && found["group"] ? found : nil
      end
    end
  end
end
