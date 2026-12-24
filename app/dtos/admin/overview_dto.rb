module Admin
  # The Overview's numbers from Admin::OverviewContext rows. No queries. Every payment is worked out exactly as the Money page
  # does (Payment.net_of_refunds), so the month's revenue and commission match it.
  class OverviewDto
    ZONE = PromoCode::TIME_ZONE
    PERIODS = %i[week month].freeze
    TOP = 4

    attr_reader :period

    def initialize(loaded, now:, month_start:, period: :month)
      @loaded = loaded
      @now = now.in_time_zone(ZONE)
      @month_start = month_start.in_time_zone(ZONE)
      @period = PERIODS.include?(period) ? period : :month
    end

    # The first moment the context must read money from for this period.
    def self.read_from(now, month_start, period)
      start = month_start.in_time_zone(ZONE)
      period == :week ? [ start, week_start(now) ].min : start
    end

    def self.week_start(now) = (now.in_time_zone(ZONE).to_date - 6).in_time_zone(ZONE)

    def month_revenue_piastres = month_shares.sum { _1[:gross] }
    def month_commission_piastres = month_shares.sum { _1[:commission] }

    # Whole percent more (or less) than last month up to the same moment; nil when last month had no income.
    def change_percent
      last = @loaded.last_month_piastres.to_i
      return nil unless last.positive?

      ((month_revenue_piastres - last) * 100.0 / last).round
    end

    # One entry per Cairo day of the period: { date:, piastres:, payments:, today: }.
    def days
      first = period == :week ? self.class.week_start(@now).to_date : @month_start.to_date
      by_day = shares.group_by { _1[:date] }
      (first..@now.to_date).map do |date|
        theirs = by_day.fetch(date, [])
        { date: date, piastres: theirs.sum { _1[:gross] }, payments: theirs.size, today: date == @now.to_date }
      end
    end

    # This month's places, biggest income first: [{ id:, name:, piastres: }].
    def top_earners
      month_shares.select { _1[:provider_id] }.group_by { _1[:provider_id] }
                  .map { |id, theirs| { id: id, name: theirs.first[:provider_name], piastres: theirs.sum { _1[:gross] } } }
                  .sort_by { -_1[:piastres] }.first(TOP)
    end

    def today
      t = @loaded.today || {}
      { sessions: t["sessions"].to_i, seats: t["seats"].to_i, cancelled: t["cancelled"].to_i }
    end

    def next_sessions
      @loaded.next_sessions.map do |s|
        booked = s["booked_count"].to_i
        capacity = s["capacity"].to_i
        { id: s["id"], provider_id: s["provider_id"], provider_name: s["provider_name"], branch_name: s["branch_name"],
          coach_name: s["coach_name"], time: time(s["starts_at"]).strftime("%-l:%M %P"), booked: booked, capacity: capacity,
          full: capacity.positive? && booked >= capacity }
      end
    end

    # Whole days since the oldest item of each queue came in; nil for an empty queue.
    def waited_days
      %w[providers support coach_approvals].to_h do |key|
        at = @loaded.oldest[key]
        [ key.to_sym, at && ((@now - time(at)) / 1.day).floor ]
      end
    end

    private

    # Every payment of the read as { date:, gross:, commission:, provider_id:, provider_name: }.
    def shares
      @shares ||= @loaded.payments.map { |p|
        amount = p["amount_piastres"].to_i
        gross, commission = Payment.net_of_refunds(gross: amount, commission: p["commission_piastres"].to_i, amount: amount,
                                                   refunded: p["refunded_piastres"].to_i)
        share(p, gross, commission)
      } + @loaded.group_payments.map { |g|
        amount = g["gross"].to_i
        gross, commission = Payment.net_of_refunds(gross: amount, commission: g["commission"].to_i, amount: amount,
                                                   refunded: g["refunded"].to_i)
        share(g, gross, commission)
      }
    end

    def share(row, gross, commission)
      at = time(row["paid_at"])
      { at: at, date: at.to_date, gross: gross, commission: commission, provider_id: row["provider_id"], provider_name: row["provider_name"] }
    end

    def month_shares = shares.select { _1[:at] >= @month_start && _1[:at] <= @now }

    def time(value) = (value.is_a?(String) ? Time.zone.parse(value) : value).in_time_zone(ZONE)
  end
end
