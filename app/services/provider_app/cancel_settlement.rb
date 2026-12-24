module ProviderApp
  # What a cancelled booking gives back, when a proposed new time for it ended unaccepted (Replacement). For a whole session that is
  # moved or cancelled it is SubscriptionService, by the same rules:
  #  - package subscription: one session returns (never below 0) and the package gets at least 7 more
  #    days from now (an `ended` package comes back to `active`);
  #  - single session: its paid, never-refunded payment is flagged `refund_needed_at` for the admin.
  # No money moves here. `settle` returns { type: "package", left:, total: } or { type: "refund", amount_piastres: }, or nil when
  # there is nothing to give back.
  module CancelSettlement
    EXTRA_DAYS = 7
    NOT_CURRENT = %w[ended cancelled payment_failed].freeze

    def self.settle(booking, now)
      sub = Subscription.lock.find_by(id: booking.subscription_id)
      return nil unless sub

      sub.provider_package_id ? return_session(sub, now) : flag_refund(sub, now)
    end

    def self.return_session(sub, now)
      sub.sessions_used = [ sub.sessions_used.to_i - 1, 0 ].max
      floor = now + EXTRA_DAYS.days
      sub.ends_at = floor if sub.ends_at < floor
      sub.status = "active" if sub.status == "ended" && reactivatable?(sub)
      sub.save!
      { type: "package", left: sub.sessions_total.to_i - sub.sessions_used, total: sub.sessions_total.to_i }
    end

    # Training subscriptions may overlap; any other kind has a one-current-per-client index.
    def self.reactivatable?(sub)
      sub.partner_type == "training" ||
        !Subscription.where(client_id: sub.client_id, partner_type: sub.partner_type).where.not(status: NOT_CURRENT).where.not(id: sub.id).exists?
    end

    def self.flag_refund(sub, now)
      payment = Payment.lock.where(subscription_id: sub.id, purpose: "subscription", status: "paid", refund_needed_at: nil)
                       .order(:created_at).first
      return flag_group_share(sub, now) if payment.nil?
      return nil if payment.refunds.exists?

      payment.update!(refund_needed_at: now)
      { type: "refund", amount_piastres: payment.amount_piastres }
    end

    # Paid by a group payment (group booking, Node migration 0135): the person's share of it is flagged, once.
    def self.flag_group_share(sub, now)
      share = ActiveRecord::Base.connection.select_value(ActiveRecord::Base.sanitize_sql_array([ <<~SQL, now, sub.id ]))
        UPDATE group_purchase_people gp SET refund_needed_at = ?, updated_at = now()
        WHERE gp.subscription_id = ? AND gp.payer = 'buyer' AND gp.refund_needed_at IS NULL
          AND EXISTS (SELECT 1 FROM payments p WHERE p.group_purchase_id = gp.group_purchase_id AND p.purpose = 'group' AND p.status = 'paid')
        RETURNING gp.share_piastres
      SQL
      share && { type: "refund", amount_piastres: share.to_i }
    end
  end
end
