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

    # `share_id`: a group booking's share (group_purchase_people) this refund gives back, on its group payment: its flag is settled.
    def self.call!(payment:, admin:, amount_piastres:, reason:, end_subscription:, expected_remaining:, share_id: nil)
      reason = CoachApp::Input.clean_text(reason.to_s).strip
      raise Invalid, "Enter a reason for the refund." if reason.empty?
      raise Invalid, "The reason must be #{REASON_MAX} characters or fewer." if reason.length > REASON_MAX
      raise Invalid, "Enter an amount above zero." unless amount_piastres.is_a?(Integer) && amount_piastres.positive?

      gateway = PaymentGateways.for(payment.provider)
      raise Invalid, "Only Paymob payments can be refunded here." unless gateway

      ::Payment.transaction do
        payment.lock!
        unless %w[subscription group].include?(payment.purpose)
          raise Invalid, "Only subscription payments can be refunded here."
        end
        # A group payment is refunded one share at a time (the Money page): never as a whole, so no share is refunded twice.
        raise Invalid, "Refund a group booking one share at a time, from the Money page." if payment.purpose == "group" && share_id.nil?
        share = share_id && payment.purpose == "group" &&
                GroupPurchasePerson.lock.find_by(id: share_id, group_purchase_id: payment.group_purchase_id)
        raise Invalid, "This share is not part of this group payment." if share_id && !share
        # One refund per share, of all or part of it: only a share still waiting for its refund (its flag is set, read under the lock).
        raise Invalid, "This share has already been refunded." if share&.refunded_at
        raise Invalid, "This share is not waiting for a refund." if share && share.refund_needed_at.nil?
        raise Invalid, "You can refund at most #{egp(share.share_piastres)} for this share." if share && amount_piastres > share.share_piastres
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
          share&.update!(refund_needed_at: nil, refunded_at: Time.current, refunded_piastres: amount_piastres, updated_at: Time.current)
          # Giving money back on either payment settles a "possible double payment".
          ::Payment.where(id: payment.id).or(::Payment.where(possible_double_of: payment.id)).update_all(possible_double_of: nil)
          ended = end_subscription && payment.subscription ? SubscriptionCancellation.cancel!(payment.subscription) : false
          # Training: one Notify request, worded by Node (refund.training.client, R20); a coach subscription keeps its email.
          # A group booking's share (purpose 'group'): the buyer is told, by the same notice (Node names the group's place).
          training = payment.purpose == "group" || (payment.subscription && training_provider(payment.subscription))
          training ? notify_training_refund(payment, amount_piastres, ended) : enqueue_email(payment, amount_piastres, ended)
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

    # Refunded training tells the client in the app, on the phone and by email (Task 13): their sessions may have gone with it.
    # Node words it (src/notify/catalog/payments.ts) and reads the place's name when it is sent. `ended`: false, or how many
    # upcoming sessions ending it cancelled (0 included).
    def self.notify_training_refund(payment, amount_piastres, ended)
      Notify.call!(type: "refund.training.client", channels: %w[in_app push email], to: { type: "client", id: payment.client_id },
                   refs: { paymentId: payment.id }, facts: { amountPiastres: amount_piastres, ended: (ended if ended) }.compact)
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
    private_class_method :enqueue_email, :notify_training_refund, :training_provider, :egp
  end
end
