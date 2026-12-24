module Admin
  # The admin home page: what is waiting for the team, how this month is going, money per day and today's sessions.
  class OverviewController < BaseController
    def index
      @now = Time.current.in_time_zone(PromoCode::TIME_ZONE)
      month_start = @now.beginning_of_month
      period = params[:period] == "week" ? :week : :month
      loaded = Admin::OverviewContext.load(now: @now, from: Admin::OverviewDto.read_from(@now, month_start, period), month_start: month_start)
      @overview = Admin::OverviewDto.new(loaded, now: @now, month_start: month_start, period: period)
      @stats = Admin::OverviewStats.call(now: @now, attention: helpers.admin_attention_counts,
                                         revenue: [ @overview.month_revenue_piastres, @overview.month_commission_piastres ])
    end
  end
end
