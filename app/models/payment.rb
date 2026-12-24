# The `payments` table is owned by the Node API (built M6). Rails reads a coach's paid subscription
# payments to compute earnings (Milestone 24). The admin's refund (Admin::PaymentRefund) sets
# `status = 'refunded'` once a payment is fully refunded.
class Payment < ApplicationRecord
  belongs_to :subscription, optional: true
  # A group booking's group payment (purpose 'group', Node migration 0135): Pay all, or the buyer's share of a split.
  belongs_to :group_purchase, optional: true
  # A late bank answer may mean the client paid twice: the other payment (set by the Node API).
  belongs_to :double_of, class_name: "Payment", foreign_key: :possible_double_of, optional: true, inverse_of: false
  has_many :refunds, -> { order(:created_at) }, class_name: "PaymentRefund", inverse_of: :payment

  # What has been given back so far (uses loaded refunds when preloaded).
  def refunded_piastres
    refunds.loaded? ? refunds.sum(&:amount_piastres) : refunds.sum(:amount_piastres)
  end

  # What can still be refunded: the amount paid less earlier refunds.
  def refundable_piastres
    amount_piastres - refunded_piastres
  end

  # The admin can refund it: a paid subscription payment (or a group booking's group payment, one share at a time) of a gateway
  # we refund through, with the gateway's transaction id, and money left to give back.
  def refundable?
    %w[subscription group].include?(purpose) && status == "paid" && provider_ref.present? && PaymentGateways.for(provider).present? &&
      refundable_piastres.positive?
  end

  # Paid, but nothing came of it (the seat was gone, the session was cancelled, the subscription couldn't
  # start): an admin sends the money back. Never counts as revenue.
  def refund_needed?
    refund_needed_at.present?
  end

  # Payments the admin should check: both are still paid, and nobody has settled the question.
  scope :possible_doubles, lambda {
    where(status: "paid").where.not(possible_double_of: nil)
      .joins("JOIN payments others ON others.id = payments.possible_double_of AND others.status = 'paid'")
  }

  def possible_double?
    possible_double_of.present?
  end

  # The status the admin sees: a paid payment with refunds reads "partly refunded".
  def display_status
    status == "paid" && refunded_piastres.positive? ? "partly_refunded" : status
  end

  # A share of this payment (gross and commission) scaled to the part not refunded, keeping
  # net = gross - commission and the net exact to the piastre: [gross, commission].
  def self.net_of_refunds(gross:, commission:, amount:, refunded:)
    return [ gross, commission ] if refunded.to_i <= 0 || amount.to_i <= 0

    kept = amount - refunded
    scaled_gross = (gross * kept).fdiv(amount).round
    scaled_net = ((gross - commission) * kept).fdiv(amount).round
    [ scaled_gross, scaled_gross - scaled_net ]
  end

  # Cards: "MasterCard •••• 2346" (just the brand or digits when only one is known). Wallets: "Wallet"
  # plus the wallet type (omitted when it is just "wallet"). Paymob puts the wallet phone number in the
  # digits, so the label never shows them (the full Paymob record shows them masked). Nil when nothing to show.
  def card_label
    return ["Wallet", (card_brand.presence unless card_brand.to_s.casecmp?("wallet"))].compact.join(" ") if self[:method] == "wallet"

    digits = "•••• #{card_last4}" if card_last4.present?
    [ card_brand.presence, digits ].compact.join(" ").presence
  end

  # When we recorded the payment as paid, in Cairo time (nil if unpaid).
  def paid_at_cairo
    paid_at&.in_time_zone(PromoCode::TIME_ZONE)
  end

  # Paymob's own timestamp for the transaction, in Cairo time.
  def provider_paid_at_cairo
    provider_paid_at&.in_time_zone(PromoCode::TIME_ZONE)
  end
end
