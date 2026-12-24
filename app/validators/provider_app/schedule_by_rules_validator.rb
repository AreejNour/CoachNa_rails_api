module ProviderApp
  # A4: whether the academy may change who its timetable belongs to, from what ScheduleByContext loaded. Academy coaches never get
  # here (BaseController, 403); a private coach's timetable is always their own.
  class ScheduleByRulesValidator
    def self.call!(loaded)
      raise ApiError.new(404, "not found") unless loaded
      raise ApiError.new(409, "academies only") unless loaded.kind == "academy"
      # Owner, 2026-12-23: only with no weekly times ahead; times whose sessions are all past don't count.
      raise ApiError.new(409, "Remove your weekly times first.") if loaded.future_times
    end
  end
end
