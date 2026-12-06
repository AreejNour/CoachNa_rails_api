# The payment providers the admin panel can move money back through. Callers ask for a payment's
# provider and get an adapter, so no admin code names a gateway. Each adapter answers
# `refund!(payment:, amount_piastres:) -> { provider_ref:, details: }` and raises RefundError (with the
# gateway's own message) when the gateway refuses or can't be reached.
module PaymentGateways
  class RefundError < StandardError; end

  ADAPTERS = { "paymob" => "PaymentGateways::Paymob" }.freeze

  # The adapter for `provider`, or nil when that provider's payments can't be refunded from here.
  def self.for(provider)
    ADAPTERS[provider.to_s]&.constantize
  end
end
