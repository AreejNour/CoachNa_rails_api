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
                 .includes(:refunds, subscription: %i[client child provider_package promo_code sport],
                           group_purchase: [ :buyer, :provider_package, { people: :subscription } ]).to_a
      shown = rows.first(PAGE_SIZE)
      { summary: at ? nil : summary(all), payments: shown.map { json(_1) },
        nextBefore: rows.size > PAGE_SIZE ? "#{time_of(shown.last).utc.iso8601(6)}_#{shown.last.id}" : nil }
    end

    def find(provider, id)
      payment = scope(provider).find_by(id: id) || raise(ApiError.new(404, "not found"))
      json(payment).merge(method: payment[:method], session: session(payment))
    end

    # The place's subscription payments, and its group bookings' group payments (Node migration 0135): two lookups joined by
    # UNION ALL, each by its own index (subscriptions_training_provider_idx then payments_subscription_unique;
    # group_purchases_provider_idx then the partial payments_group_purchase_idx). An OR across them would read payments whole.
    def scope(provider)
      ids = ActiveRecord::Base.sanitize_sql_array([ <<~SQL, provider.id, provider.id ])
        SELECT p.id FROM subscriptions s JOIN payments p ON p.subscription_id = s.id AND p.purpose = 'subscription'
        WHERE s.provider_id = ? AND s.partner_type = 'training'
        UNION ALL
        SELECT p.id FROM group_purchases g JOIN payments p ON p.group_purchase_id = g.id AND p.group_purchase_id IS NOT NULL AND p.purpose = 'group'
        WHERE g.provider_id = ?
      SQL
      Payment.where(status: %w[paid refunded]).where("payments.id IN (#{ids})")
    end

    # What a payment bought: its subscription's package, or its group's.
    PACKAGE_OF = "COALESCE((SELECT provider_package_id FROM subscriptions WHERE id = payments.subscription_id), " \
                 "(SELECT provider_package_id FROM group_purchases WHERE id = payments.group_purchase_id))".freeze

    def filtered(provider, f)
      list = scope(provider)
      list = list.where("#{WHEN} >= ?", time(f[:from])) if f[:from].present?
      list = list.where("#{WHEN} < ?", time(f[:to])) if f[:to].present?
      case one_of(f[:kind], KINDS)
      when "package" then list = list.where("#{PACKAGE_OF} IS NOT NULL")
      when "single" then list = list.where("#{PACKAGE_OF} IS NULL")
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
      counted = payments.where(status: "paid", refund_needed_at: nil).select(:id, :amount_piastres, :subscription_id, :purpose, :group_purchase_id)
                        .includes(:refunds, subscription: :promo_code, group_purchase: { people: :subscription }).to_a
      shares = counted.map { share_of(_1) }
      link = counted.each_index.select { source(counted[_1]) == "booking_link" }
      { paidPiastres: shares.sum(&:gross), commissionPiastres: shares.sum(&:commission), sharePiastres: shares.sum(&:net),
        counted: counted.size, notCounted: payments.count - counted.size,
        # Quick book link: the place's share of the counted payments bought on its booking link.
        linkPiastres: shares.values_at(*link).sum(&:net) }
    end

    def counted?(payment) = payment.status == "paid" && !payment.refund_needed?

    # Quick book link: "booking_link" when bought on the place's link, else "app". From the subscriptions already loaded:
    # a group payment's people all bought the same way, so the first person the buyer paid for who still has one says it.
    def source(payment)
      sub = if payment.purpose == "group"
        payment.group_purchase.people.find { _1.payer == "buyer" && _1.subscription }&.subscription
      else
        payment.subscription
      end
      sub&.source == "booking_link" ? "booking_link" : "app"
    end

    def status(payment)
      return "refunded" if payment.status == "refunded"
      return "being_refunded" if payment.refund_needed?

      payment.refunded_piastres.positive? ? "partly_refunded" : "paid"
    end

    # What a payment is worth to the place. A group payment: what the place keeps of each share it paid for (not one
    # waiting for a refund; a refunded one by what was not given back), each with its commission. A group payment is refunded one share at a time, so
    # the people are counted one by one, never scaled. `before_refund: true`: as it was before any refund (every person).
    def share_of(payment, before_refund: false)
      return CoachApp::PaymentShare.of(payment, refunded: before_refund ? 0 : payment.refunded_piastres) unless payment.purpose == "group"

      paid_for = payment.group_purchase.people.select { _1.payer == "buyer" }
      paid_for = paid_for.select { _1.refund_needed_at.nil? } unless before_refund
      # A share refunded in part counts what the place kept (scaled as an ordinary partial refund); refunded whole, nothing.
      kept = paid_for.map do |p|
        Payment.net_of_refunds(gross: p.share_piastres, commission: p.subscription&.commission_piastres.to_i,
                               amount: p.share_piastres, refunded: before_refund ? 0 : p.refunded_piastres)
      end
      CoachApp::PaymentShare::Share.new(gross: kept.sum(&:first), commission: kept.sum(&:last))
    end

    # A group payment as a row: the buyer, what the group bought, and how many people it paid for.
    def group_json(payment)
      group = payment.group_purchase
      first = group.people.find { _1.payer == "buyer" }&.subscription
      share = share_of(payment, before_refund: !counted?(payment))
      {
        id: payment.id, paidAt: time_of(payment).iso8601, status: status(payment),
        clientFirstName: group.buyer.full_name.to_s.split.first || "", childFirstName: nil,
        kind: group.provider_package_id ? "package" : "single", packageName: group.provider_package&.name,
        sessions: first&.sessions_total, days: group.provider_package&.duration_days, sport: first&.sport_key,
        paidPiastres: share.gross, commissionPiastres: share.commission, sharePiastres: share.net,
        refundedPiastres: payment.refunded_piastres, commissionPercent: first&.commission_percent.to_f,
        groupPeople: group.people.count { _1.payer == "buyer" }, source: source(payment)
      }
    end

    # One not counted shows what it was before the refund.
    def json(payment)
      return group_json(payment) if payment.purpose == "group"

      sub = payment.subscription
      share = counted?(payment) ? CoachApp::PaymentShare.of(payment) : CoachApp::PaymentShare.of(payment, refunded: 0)
      {
        id: payment.id, paidAt: time_of(payment).iso8601, status: status(payment),
        clientFirstName: sub.client.full_name.to_s.split.first || "", childFirstName: sub.child&.first_name,
        kind: sub.provider_package_id ? "package" : "single", packageName: sub.provider_package&.name,
        sessions: sub.sessions_total, days: sub.provider_package&.duration_days, sport: sub.sport_key,
        paidPiastres: share.gross, commissionPiastres: share.commission, sharePiastres: share.net,
        refundedPiastres: payment.refunded_piastres, commissionPercent: sub.commission_percent.to_f, source: source(payment)
      }
    end

    # The session a single purchase is for. A group's (one session, no package): through the subscriptions of the people the
    # buyer paid for, which all book that one session; one statement for them all, by bookings_subscription_idx.
    def session(payment)
      subscription_ids = single_subscription_ids(payment)
      return nil if subscription_ids.empty?

      slot = SessionSlot.includes(:branch, :coach).joins(:bookings).where(bookings: { subscription_id: subscription_ids })
                        .order(Arel.sql("(bookings.status = 'booked') DESC, bookings.created_at DESC")).first
      slot && { slotId: slot.id, startsAt: slot.starts_at.iso8601, endsAt: slot.ends_at.iso8601, branchName: slot.branch.name,
                coachName: slot.coach&.name }
    end

    # The subscriptions holding a single purchase's booking; none for a package (a person's or a group's).
    def single_subscription_ids(payment)
      if payment.purpose == "group"
        group = payment.group_purchase
        return [] if group.provider_package_id

        group.people.select { _1.payer == "buyer" }.filter_map(&:subscription_id)
      else
        sub = payment.subscription
        sub.nil? || sub.provider_package_id ? [] : [ sub.id ]
      end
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

    private_class_method :scope, :filtered, :summary, :counted?, :status, :json, :session, :single_subscription_ids, :time_of, :one_of, :time, :cursor_of,
                         :share_of, :group_json, :source
  end
end
