# Query shape: one query; the flagged shares by group_purchase_people_refund_idx (partial, refund_needed_at IS NOT NULL), their
# group payment by payments_group_purchase_idx, the person and the place by primary key. 2026-12-24.
module Admin
  # Group booking shares to refund (Node migration 0135): a person's seat the buyer paid that was cancelled in time, or a group
  # payment that arrived after its seats were gone. Refunded one share at a time on the group payment (PaymentRefund, share_id).
  module GroupShareRefunds
    Row = Data.define(:share_id, :group_id, :payment, :name, :client_id, :place, :share_piastres, :flagged_at)

    SQL = <<~SQL.freeze
      SELECT gp.id AS share_id, gp.group_purchase_id AS group_id, pay.id AS payment_id, gp.share_piastres, gp.refund_needed_at,
             COALESCE(NULLIF(gp.full_name, ''), k.first_name, c.full_name) AS name, gp.client_id, pr.name AS place
      FROM group_purchase_people gp
      JOIN payments pay ON pay.group_purchase_id = gp.group_purchase_id AND pay.purpose = 'group' AND pay.status IN ('paid', 'refunded')
      JOIN clients c ON c.id = gp.client_id
      LEFT JOIN client_children k ON k.id = gp.child_id
      JOIN group_purchases g ON g.id = gp.group_purchase_id
      JOIN providers pr ON pr.id = g.provider_id
      WHERE gp.refund_needed_at IS NOT NULL
      ORDER BY gp.refund_needed_at DESC
      LIMIT 200
    SQL

    def self.call
      rows = ActiveRecord::Base.connection.select_all(SQL, "GroupShareRefunds").to_a
      payments = ::Payment.where(id: rows.pluck("payment_id").uniq).includes(:refunds).index_by(&:id)
      rows.map do |r|
        Row.new(share_id: r["share_id"], group_id: r["group_id"], payment: payments[r["payment_id"]], name: r["name"], client_id: r["client_id"],
                place: r["place"], share_piastres: r["share_piastres"].to_i, flagged_at: r["refund_needed_at"])
      end
    end
  end
end
