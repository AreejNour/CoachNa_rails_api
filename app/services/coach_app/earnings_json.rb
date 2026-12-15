module CoachApp
  # The coach's earnings summary plus a per-subscription breakdown, newest paid first.
  module EarningsJson
    def self.call(payments)
      items = payments.map { |payment| item(payment) }
      {
        summary: {
          grossPiastres: items.sum { |i| i[:grossPiastres] },
          commissionPiastres: items.sum { |i| i[:commissionPiastres] },
          netPiastres: items.sum { |i| i[:netPiastres] },
          subscriptionCount: items.size
        },
        items: items
      }
    end

    def self.item(payment)
      sub = payment.subscription
      share = PaymentShare.of(payment)
      {
        id: payment.id,
        clientFirstName: sub.client.full_name.to_s.split.first || "",
        packageName: sub.coach_package&.name,
        paidAt: payment.paid_at&.iso8601,
        grossPiastres: share.gross,
        commissionPiastres: share.commission,
        netPiastres: share.net
      }
    end
  end
end
