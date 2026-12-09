module ProviderApp
  # Weekly sessions are scheduled in Egyptian wall-clock time; the Rails app zone stays UTC.
  module ScheduleTime
    ZONE = ActiveSupport::TimeZone["Africa/Cairo"]
  end
end
