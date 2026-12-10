module Admin
  # CoachNa's business-wide money picture (Milestone 37): per-coach income, the commission CoachNa
  # earned, and what is owed to each coach — read-only, from PAID subscription payments only.
  # Mirrors the M24 coach-earnings math (CoachApp::Earnings): gross = payments.amount_piastres,
  # commission = the subscription's commission_piastres snapshot, net = gross - commission. A
  # subscription with N paid payments contributes its commission N times (same payment rows as M24).
  # A payment flagged refund_needed (a single session paid after its seat was gone) is not income.
  # Refunds come out: a partly refunded payment's gross and commission scale to the part kept.
  module MoneyOverview
    CoachRow = Data.define(:coach_id, :coach_name, :gross_piastres, :commission_piastres,
                           :net_piastres, :subscription_count)
    Totals = Data.define(:gross_piastres, :commission_piastres, :net_piastres,
                         :coach_count, :subscription_count)
    Overview = Data.define(:totals, :coaches)

    def self.call
      refunded = ::PaymentRefund.group(:payment_id).select("payment_id, SUM(amount_piastres) AS refunded_piastres")
      rows = Payment.where(purpose: "subscription", status: "paid", refund_needed_at: nil)
                    .joins(subscription: :coach)
                    .joins("LEFT JOIN (#{refunded.to_sql}) refunds ON refunds.payment_id = payments.id")
                    .pluck(Arel.sql("coaches.id"),
                           Arel.sql("coaches.full_name"),
                           Arel.sql("payments.amount_piastres"),
                           Arel.sql("subscriptions.commission_piastres"),
                           Arel.sql("COALESCE(refunds.refunded_piastres, 0)"))

      # Per payment first: a partly refunded payment counts net of its refunds (Payment.net_of_refunds).
      coaches = rows.group_by { |id, name, *| [ id, name ] }.map { |(id, name), payments|
        shares = payments.map { |*, amount, commission, refunded_sum|
          Payment.net_of_refunds(gross: amount, commission: commission, amount: amount, refunded: refunded_sum.to_i)
        }
        gross = shares.sum(&:first)
        commission = shares.sum(&:last)
        CoachRow.new(coach_id: id, coach_name: name, gross_piastres: gross,
                     commission_piastres: commission, net_piastres: gross - commission,
                     subscription_count: payments.size)
      }.sort_by { |c| -c.gross_piastres }

      totals = Totals.new(
        gross_piastres: coaches.sum(&:gross_piastres),
        commission_piastres: coaches.sum(&:commission_piastres),
        net_piastres: coaches.sum(&:net_piastres),
        coach_count: coaches.size,
        subscription_count: coaches.sum(&:subscription_count),
      )

      Overview.new(totals: totals, coaches: coaches)
    end
  end
end
