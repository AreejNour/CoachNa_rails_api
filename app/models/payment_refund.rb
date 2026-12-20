# The `payment_refunds` table is owned by the Node schema (migration 0034); the Rails admin writes it
# (Admin::PaymentRefund). One row per refund sent through the payment's gateway; a payment's refunded
# total is the sum of its rows.
class PaymentRefund < ApplicationRecord
  belongs_to :payment
  belongs_to :admin_user

  # Never kept from the gateway's answer, at any depth: its signature, and who paid (a client can delete their account).
  NOT_KEPT = %w[hmac billing_data shipping_data public_customer_fingerprint].freeze

  # The gateway's answer as stored.
  def self.redact(value)
    case value
    when Hash then value.each_with_object({}) { |(k, v), out| out[k.to_s] = redact(v) unless NOT_KEPT.include?(k.to_s) }
    when Array then value.map { |v| redact(v) }
    else value
    end
  end

  def created_at_cairo
    created_at&.in_time_zone(PromoCode::TIME_ZONE)
  end
end
