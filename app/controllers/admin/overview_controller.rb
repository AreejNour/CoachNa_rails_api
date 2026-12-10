module Admin
  # The admin home page: what is waiting for the team and how this month is going.
  class OverviewController < BaseController
    def index
      @stats = Admin::OverviewStats.call(attention: helpers.admin_attention_counts)
      @now = Time.current.in_time_zone(PromoCode::TIME_ZONE)
    end
  end
end
