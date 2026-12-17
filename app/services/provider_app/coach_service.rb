module ProviderApp
  # What already takes the coach's time.
  class CoachService
    def initialize(week) = @week = week

    # The coach's published hours that private time here can't have: everything at other branches, and groups at this one.
    # `without`: the weekly times being deleted. [[weekday, from, to]]
    def hours_taken(without: [])
      @week.times.select { _1.published && @week.of_coach?(_1) && (_1.group? || _1.branch_id != @week.branch.id) && without.exclude?(_1.id) }
           .map { [ _1.weekday, _1.from, _1.to ] }
    end
  end
end
