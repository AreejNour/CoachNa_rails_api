module ProviderApp
  # What clients paid a private coach or academy, newest first, with CoachNa's commission and their share. The sum
  # (with the first page) covers the whole filtered period; a payment refunded in full, or waiting to be, is listed but not counted.
  module Payments
    PAGE_SIZE = 30
    KINDS = %w[package single].freeze
    STATUSES = %w[paid refunded].freeze
    WHEN = "COALESCE(payments.paid_at, payments.created_at)".freeze

    module_function

    # filters: from, to (ISO, `to` left out), kind, status, before (the last page's `nextBefore`)
    def list(provider, filters)
      all = filtered(provider, filters)
      page = all
      if filters[:before].present?
        at, id = cursor_of(filters[:before])
        page = all.where("(#{WHEN}, payments.id) < (?, ?)", at, id)
      end
      rows = page.order(Arel.sql("#{WHEN} DESC, payments.id DESC")).limit(PAGE_SIZE + 1)
                 .includes(:refunds, subscription: %i[client child provider_package promo_code sport]).to_a
      shown = rows.first(PAGE_SIZE)
      { summary: at ? nil : summary(all), payments: shown.map { json(_1) },
        nextBefore: rows.size > PAGE_SIZE ? "#{time_of(shown.last).utc.iso8601(6)}_#{shown.last.id}" : nil }
    end

    def find(provider, id)
      payment = scope(provider).find_by(id: id) || raise(ApiError.new(404, "not found"))
      json(payment).merge(method: payment[:method], session: session(payment))
    end

    def scope(provider)
      Payment.where(purpose: "subscription", status: %w[paid refunded]).joins(:subscription)
             .where(subscriptions: { provider_id: provider.id, partner_type: "training" })
    end

    def filtered(provider, f)
      list = scope(provider)
      list = list.where("#{WHEN} >= ?", time(f[:from])) if f[:from].present?
      list = list.where("#{WHEN} < ?", time(f[:to])) if f[:to].present?
      case one_of(f[:kind], KINDS)
      when "package" then list = list.where.not(subscriptions: { provider_package_id: nil })
      when "single" then list = list.where(subscriptions: { provider_package_id: nil })
      end
      refunded = "payments.status = 'refunded' OR payments.refund_needed_at IS NOT NULL OR EXISTS (SELECT 1 FROM payment_refunds r WHERE r.payment_id = payments.id)"
      case one_of(f[:status], STATUSES)
      when "refunded" then list.where(refunded)
      when "paid" then list.where.not(refunded)
      else list
      end
    end

    def summary(payments)
      # Only what the sum needs: a payment also carries the bank's whole answer.
      counted = payments.where(status: "paid", refund_needed_at: nil).select(:id, :amount_piastres, :subscription_id).includes(:refunds, subscription: :promo_code).to_a
      shares = counted.map { CoachApp::PaymentShare.of(_1) }
      { paidPiastres: shares.sum(&:gross), commissionPiastres: shares.sum(&:commission), sharePiastres: shares.sum(&:net),
        counted: counted.size, notCounted: payments.count - counted.size }
    end

    def counted?(payment) = payment.status == "paid" && !payment.refund_needed?

    def status(payment)
      return "refunded" if payment.status == "refunded"
      return "being_refunded" if payment.refund_needed?

      payment.refunded_piastres.positive? ? "partly_refunded" : "paid"
    end

    # One not counted shows what it was before the refund.
    def json(payment)
      sub = payment.subscription
      share = counted?(payment) ? CoachApp::PaymentShare.of(payment) : CoachApp::PaymentShare.of(payment, refunded: 0)
      {
        id: payment.id, paidAt: time_of(payment).iso8601, status: status(payment),
        clientFirstName: sub.client.full_name.to_s.split.first || "", childFirstName: sub.child&.first_name,
        kind: sub.provider_package_id ? "package" : "single", packageName: sub.provider_package&.name,
        sessions: sub.sessions_total, days: sub.provider_package&.duration_days, sport: sub.sport_key,
        paidPiastres: share.gross, commissionPiastres: share.commission, sharePiastres: share.net,
        refundedPiastres: payment.refunded_piastres, commissionPercent: sub.commission_percent.to_f
      }
    end

    # The session a single purchase is for.
    def session(payment)
      return nil if payment.subscription.provider_package_id

      slot = SessionSlot.includes(:branch, :coach).joins(:bookings).where(bookings: { subscription_id: payment.subscription_id })
                        .order(Arel.sql("(bookings.status = 'booked') DESC, bookings.created_at DESC")).first
      slot && { slotId: slot.id, startsAt: slot.starts_at.iso8601, endsAt: slot.ends_at.iso8601, branchName: slot.branch.name,
                coachName: slot.coach&.name }
    end

    def time_of(payment) = payment.paid_at || payment.created_at

    def one_of(value, allowed)
      return nil if value.blank?

      allowed.include?(value) ? value : CoachApp::Input.invalid!
    end

    def time(value)
      Time.iso8601(value.to_s)
    rescue ArgumentError
      CoachApp::Input.invalid!
    end

    def cursor_of(value)
      stamp, id = value.to_s.split("_", 2)
      CoachApp::Input.invalid! unless CoachApp::Notifications::UUID.match?(id.to_s)
      [ time(stamp), id ]
    end

    private_class_method :scope, :filtered, :summary, :counted?, :status, :json, :session, :time_of, :one_of, :time, :cursor_of
  end
end
