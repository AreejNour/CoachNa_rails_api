# The `payments` table is owned by the Node API (built M6). Rails reads a coach's paid subscription
# payments to compute earnings (Milestone 24).
class Payment < ApplicationRecord
  belongs_to :subscription, optional: true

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
