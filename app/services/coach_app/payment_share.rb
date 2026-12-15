module CoachApp
  # What one paid subscription payment is worth to whoever sold it: what the client paid, CoachNa's commission and
  # the share. One calculation for nutrition coaches, private coaches and academies.
  # A CoachNa-funded code is CoachNa's business: the seller sees the list price and the plain commission (both put the
  # discount back), and the same share. Codes they funded show the real amounts, since they gave that discount.
  # `refunded` (piastres): a partly refunded payment counts only what was kept; the share scales with it.
  module PaymentShare
    Share = Data.define(:gross, :commission) do
      def net = gross - commission
    end

    def self.of(payment, refunded: payment.refunded_piastres)
      sub = payment.subscription
      put_back = sub.promo_code&.funded_by == "platform" ? sub.discount_piastres : 0
      gross, commission = Payment.net_of_refunds(gross: payment.amount_piastres + put_back, commission: sub.commission_piastres + put_back,
                                                 amount: payment.amount_piastres, refunded: refunded)
      Share.new(gross: gross, commission: commission)
    end
  end
end
