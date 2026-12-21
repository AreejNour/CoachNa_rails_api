module ProviderApp
  # The answer to the app: the coach's weekly times at this branch, and what the coach should know about booked sessions.
  class WeeklyTimesResponseDto
    def initialize(result) = @result = result

    def as_json(*)
      { rules: @result.times.sort_by { [ _1.weekday, _1.from ] }.map { AvailabilityRuleJson.call(_1, sport_keys: @result.sport_keys) },
        keptBooked: @result.kept_booked, closedPrivate: @result.closed_private, bookedPrivate: @result.booked_private }
    end
  end
end
