module ProviderApp
  # What a cancelled session gives back, run inside SessionCancellation's transaction after the slot is
  # locked and marked cancelled. For each still-`booked` booking:
  #  - package subscription: one session returns (never below 0) and the package gets at least 7 more
  #    days from now (an `ended` package comes back to `active`);
  #  - single session: its paid, never-refunded payment is flagged `refund_needed_at` for the admin.
  # No money moves here. Returns { client_id => outcome } where outcome is
  # { type: "package", left:, total: } or { type: "refund", amount_piastres: }; clients with nothing
  # to give back are absent.
  module CancelSettlement
    EXTRA_DAYS = 7
    NOT_CURRENT = %w[ended cancelled payment_failed].freeze

    def self.call(slot:, now:)
      outcomes = {}
      slot.bookings.active.order(:created_at, :id).each do |booking|
        outcome = settle(booking, now)
        outcomes[booking.client_id] = outcome if outcome
      end
      outcomes
    end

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
      return nil if payment.nil? || payment.refunds.exists?

      payment.update!(refund_needed_at: now)
      { type: "refund", amount_piastres: payment.amount_piastres }
    end
  end
end
