module Admin
  # Gives a patient money back for a payment, all of it or part of it, through the payment's gateway
  # (PaymentGateways), then records it: a `payment_refunds` row, `status = 'refunded'` once nothing is
  # left, optionally the subscription cancelled, and the patient's "we refunded you" email.
  #
  # The payment row is locked FOR UPDATE before the remaining balance is computed and stays locked
  # through the gateway call, so two admins refunding at once can never give back more than was paid.
  # `expected_remaining` is what was left to refund when the admin's page was drawn: if that has changed,
  # nothing is sent. So the same form sent twice (a slow gateway, a double click) refunds only once.
  # A gateway refusal raises PaymentGateways::RefundError (its message is the gateway's) and records nothing.
  module PaymentRefund
    class Invalid < StandardError; end

    # The gateway confirmed the refund but recording it failed (the transaction is rolled back, so
    # nothing is stored). Money has moved: the admin must record it by hand and must not retry.
    class RecordingFailed < StandardError
      attr_reader :provider_ref, :amount_piastres, :payment_id

      def initialize(payment_id:, amount_piastres:, provider_ref:, cause_message:)
        @payment_id = payment_id
        @amount_piastres = amount_piastres
        @provider_ref = provider_ref
        super("Refund #{provider_ref} confirmed by the gateway but not recorded: #{cause_message}")
      end
    end

    REASON_MAX = 500

    def self.call!(payment:, admin:, amount_piastres:, reason:, end_subscription:, expected_remaining:)
      reason = CoachApp::Input.clean_text(reason.to_s).strip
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
        unless expected_remaining == remaining
          raise Invalid, "This payment has changed since you opened the page, so nothing was refunded now. " \
                         "#{egp(payment.refunded_piastres)} has been refunded so far. Check it, then try again if you still need to."
        end
        if amount_piastres > remaining
          raise Invalid, "You can refund at most #{egp(remaining)} on this payment."
        end

        result = gateway.refund!(payment: payment, amount_piastres: amount_piastres)
        begin
          refund = ::PaymentRefund.create!(payment: payment, admin_user_id: admin.id, amount_piastres: amount_piastres,
                                           reason: reason, provider_ref: result[:provider_ref],
                                           provider_details: ::PaymentRefund.redact(result[:details]))
          payment.update!(status: "refunded") if amount_piastres == remaining
          # The money went back: a "refund needed" flag is settled.
          payment.update!(refund_needed_at: nil) if payment.refund_needed?
          # Giving money back on either payment settles a "possible double payment".
          ::Payment.where(id: payment.id).or(::Payment.where(possible_double_of: payment.id)).update_all(possible_double_of: nil)
          ended = end_subscription ? SubscriptionCancellation.cancel!(payment.subscription) : false
          enqueue_email(payment, amount_piastres, ended)
          push_training_refund(payment, amount_piastres, ended)
          refund
        rescue StandardError => e
          # Only reached after the gateway confirmed: log everything needed to reconcile by hand.
          Rails.logger.error("[admin-refund] gateway refunded but recording failed: payment_id=#{payment.id} " \
                             "amount_piastres=#{amount_piastres} gateway_ref=#{result[:provider_ref]} " \
                             "error=#{e.class}: #{e.message}")
          raise RecordingFailed.new(payment_id: payment.id, amount_piastres: amount_piastres,
                                    provider_ref: result[:provider_ref], cause_message: e.message)
        end
      end
    end

    # The patient's email; skipped when we have no address for them, or no one to name. A coach
    # subscription names its coach; a training session payment (no coach) names the provider (the
    # private coach or academy) and says "your session" or "your package" (data.kind). `ended` is false,
    # or how many upcoming sessions ending it cancelled.
    def self.enqueue_email(payment, amount_piastres, ended)
      sub = payment.subscription
      client = sub&.client
      return if client.nil? || client.email.blank?

      coach_name = sub.coach&.full_name.presence
      provider = coach_name ? nil : training_provider(sub)
      unnamed = provider&.deleted_private_coach?
      provider_name = unnamed ? "your private coach" : provider&.name.presence
      return unless coach_name || provider_name

      kind = (sub.provider_package_id ? "package" : "session") if provider_name

      CoachApp::Outbox.enqueue_and_publish_after_commit!(
        kind: "email",
        payload: {
          to: client.email,
          template: "payment_refunded",
          firstName: client.full_name.to_s.split.first,
          data: { amountEgp: amount_egp(amount_piastres), coachName: coach_name || provider_name, unnamed: (true if unnamed), kind: kind,
                  subscriptionEnded: (ended ? "true" : "false"),
                  cancelledSessions: (ended.to_s if kind && ended && ended.positive?) }.compact
        }.compact,
      )
    end

    def self.training_provider(sub)
      ::Provider.find_by(id: sub.provider_id) if sub.partner_type == "training"
    end

    # Refunded training also tells the client in the app: their sessions may have gone with it.
    def self.push_training_refund(payment, amount_piastres, ended)
      sub = payment.subscription
      provider = sub && training_provider(sub)
      return unless provider

      amount = amount_egp(amount_piastres)
      name = provider.deleted_private_coach? ? { ar: "مدربك الخاص", en: "your private coach" } : { ar: provider.name, en: provider.name }
      body = if sub.provider_package_id
        { ar: [ "باقتك مع #{name[:ar]}.", ("انتهت باقتك." if ended), (cancelled_ar(ended) if ended) ],
          en: [ "Your package with #{name[:en]}.", ("Your package has ended." if ended), (cancelled_en(ended) if ended) ] }
      else
        off = ended && ended.positive?
        { ar: [ "حصتك مع #{name[:ar]}.", ("تم إلغاؤها." if off) ], en: [ "Your session with #{name[:en]}.", ("It was cancelled." if off) ] }
      end
      CoachApp::Outbox.push!(
        payload: { recipient: { type: "client", id: payment.client_id },
                   title: { ar: "أعدنا إليك #{ar_digits(amount)} جنيه", en: "We refunded EGP #{amount}" },
                   body: body.transform_values { _1.compact.join(" ") },
                   data: { screen: "training_bookings" } },
        type: "refund"
      )
    end

    def self.cancelled_ar(count)
      case count
      when 0 then nil
      when 1 then "أُلغيت حصتك القادمة."
      when 2 then "أُلغيت حصتاك القادمتان."
      else "أُلغيت حصصك الـ#{ar_digits(count)} القادمة."
      end
    end

    def self.cancelled_en(count)
      return if count.zero?

      count == 1 ? "Your upcoming session was cancelled." : "Your #{count} upcoming sessions were cancelled."
    end

    def self.ar_digits(value)
      value.to_s.gsub(/\d/) { ProviderApp::SessionTimeText::AR_DIGITS[_1.to_i] }.sub(".", "٫")
    end

    # "150" or "150.50", as the email shows it.
    def self.amount_egp(piastres)
      pounds, rest = piastres.divmod(100)
      rest.zero? ? pounds.to_s : format("%d.%02d", pounds, rest)
    end

    def self.egp(piastres)
      ActiveSupport::NumberHelper.number_to_currency(piastres / 100.0, unit: "EGP ", precision: 2)
    end

    public_class_method :amount_egp
    private_class_method :enqueue_email, :push_training_refund, :training_provider, :cancelled_ar, :cancelled_en, :ar_digits, :egp
  end
end
