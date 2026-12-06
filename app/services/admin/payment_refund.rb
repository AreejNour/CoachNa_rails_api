module Admin
  # Gives a patient money back for a payment, all of it or part of it, through the payment's gateway
  # (PaymentGateways), then records it: a `payment_refunds` row, `status = 'refunded'` once nothing is
  # left, optionally the subscription cancelled, and the patient's "we refunded you" email.
  #
  # The payment row is locked FOR UPDATE before the remaining balance is computed and stays locked
  # through the gateway call, so two admins refunding at once can never give back more than was paid.
  # A gateway refusal raises PaymentGateways::RefundError (its message is the gateway's) and records nothing.
  module PaymentRefund
    class Invalid < StandardError; end

    REASON_MAX = 500

    def self.call!(payment:, admin:, amount_piastres:, reason:, end_subscription:)
      reason = reason.to_s.strip
      raise Invalid, "Enter a reason for the refund." if reason.empty?
      raise Invalid, "The reason must be #{REASON_MAX} characters or fewer." if reason.length > REASON_MAX
      raise Invalid, "Enter an amount above zero." unless amount_piastres.is_a?(Integer) && amount_piastres.positive?

      gateway = PaymentGateways.for(payment.provider)
      raise Invalid, "Only Paymob payments can be refunded here." unless gateway

      ::Payment.transaction do
        payment.lock!
        unless payment.purpose == "subscription"
          raise Invalid, "Only subscription payments can be refunded here."
        end
        unless payment.status == "paid" && payment.provider_ref.present?
          raise Invalid, "This payment can't be refunded (it is #{payment.status.to_s.humanize.downcase})."
        end

        remaining = payment.refundable_piastres
        if amount_piastres > remaining
          raise Invalid, "You can refund at most #{egp(remaining)} on this payment."
        end

        result = gateway.refund!(payment: payment, amount_piastres: amount_piastres)
        refund = ::PaymentRefund.create!(payment: payment, admin_user_id: admin.id, amount_piastres: amount_piastres,
                                         reason: reason, provider_ref: result[:provider_ref],
                                         provider_details: ::PaymentRefund.redact(result[:details]))
        payment.update!(status: "refunded") if amount_piastres == remaining
        ended = end_subscription ? SubscriptionCancellation.cancel!(payment.subscription) : false
        enqueue_email(payment, amount_piastres, ended)
        refund
      end
    end

    # The patient's email; skipped when we have no address for them, or no coach to name (a gym
    # subscription: the email is written for coach subscriptions only).
    def self.enqueue_email(payment, amount_piastres, ended)
      sub = payment.subscription
      client = sub&.client
      return if client&.email.blank? || sub.coach&.full_name.blank?

      CoachApp::Outbox.enqueue_and_publish_after_commit!(
        kind: "email",
        payload: {
          to: client.email,
          template: "payment_refunded",
          firstName: client.full_name.to_s.split.first,
          data: { amountEgp: amount_egp(amount_piastres), coachName: sub.coach.full_name,
                  subscriptionEnded: ended.to_s }
        }.compact,
      )
    end

    # "150" or "150.50", as the email shows it.
    def self.amount_egp(piastres)
      pounds, rest = piastres.divmod(100)
      rest.zero? ? pounds.to_s : format("%d.%02d", pounds, rest)
    end

    def self.egp(piastres)
      ActiveSupport::NumberHelper.number_to_currency(piastres / 100.0, unit: "EGP ", precision: 2)
    end

    private_class_method :enqueue_email, :amount_egp, :egp
  end
end
