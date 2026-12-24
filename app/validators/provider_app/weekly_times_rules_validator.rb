module ProviderApp
  # Whether this user may save these weekly times, from what was loaded.
  class WeeklyTimesRulesValidator
    def self.call!(week, input) = new(week, input).call!

    # A4: the academy-wide timetable is saved for every open branch, so the user must be allowed to plan each.
    def self.academy_wide!(academy)
      raise ApiError.new(409, "schedule is not academy-wide") unless academy.academy? && academy.provider.schedule_by == "academy"
      raise ApiError.new(404, "branch not found") if academy.active_branch_ids.empty?
      raise ApiError.new(403, "forbidden") unless academy.active_branch_ids.all? { academy.allows?("schedule.manage", _1) }
    end

    def initialize(week, input) = (@week, @input = week, input)

    def call!
      sports_known!
      refuse!(409, "schedule not editable in current state") unless @week.provider.week_editable?
      refuse!(404, "branch not found") unless @week.branch
      refuse!(404, "coach not found") unless @input.coach_id.nil? || (@week.coach&.coaches && @week.coach.status != "removed")
      refuse!(404, "not found") unless groups_found?
      # One coach for everything: in some parts nobody (the owner), in others somebody else.
      CoachApp::Input.invalid!(:branch_id) unless @input.parts.all? { @week.asks_this_coach?(_1) }
      refuse!(403, "forbidden") unless allowed?
      # A4: a time with no coach needs nobody at the branch.
      refuse!(409, "coach not at this branch") if @week.academy? && @week.calendar? && needs_coach_here? && !@week.coach_works_here?
      refuse!(409, "branch is hidden") if !@week.gym? && offers_times? && @week.branch.status == "hidden"
    end

    private

    # Every sport key sent is one CoachNa has (a 400 on `sport`, as before), from what the context read.
    def sports_known! = [ *@input.week&.range_sports&.map(&:last), *@input.groups.map(&:sport) ].compact.uniq.each { @week.sport_id_of!(_1) }

    def groups_found? = (@input.time_ids - edited_times.map(&:id)).empty?
    def edited_times = @edited_times ||= @week.times.select { _1.group? && @input.time_ids.include?(_1.id) }

    def allowed?
      [ @week.branch.id, *edited_times.map(&:branch_id) ].uniq.all? { @week.allows?("schedule.manage", _1) } &&
        (!changes_session_minutes? || @week.allows?("branch.edit", @week.branch.id))
    end

    def changes_session_minutes? = @input.week && @input.week.session_minutes != @week.branch.session_minutes
    def offers_times? = @input.week || @input.groups.any? { !_1.deleted? }

    # A group that stays with its coach at its branch may be saved even if the coach has left the branch since.
    def needs_coach_here?
      @input.week || @input.groups.any? do |group|
        times = edited_times.select { group.time_ids.include?(_1.id) }
        group.weekdays.any? do |weekday|
          time = times.find { _1.weekday == weekday }
          time.nil? || time.branch_id != group.branch_id || time.coach_id != @week.coach_of(group.coach_id)
        end
      end
    end

    def refuse!(status, message) = raise(ApiError.new(status, message))
  end
end
