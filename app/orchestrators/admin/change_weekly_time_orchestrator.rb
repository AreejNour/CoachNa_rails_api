module Admin
  # An admin adds, edits, publishes, unpublishes or removes one weekly time of a private coach or academy, with its sessions of
  # the next 8 weeks. Everything is saved or nothing is.
  class ChangeWeeklyTimeOrchestrator
    ATTEMPTS = 3
    Changed = ProviderApp::WeeklyTimesWriter::Changed
    SOMEONE_ELSE_SAVED = ProviderApp::SaveWeeklyTimesOrchestrator::SOMEONE_ELSE_SAVED
    # `time`: as it is now, nil once removed. `other_time`: one its coach has at the same hour, at `other_branch`; nil when none.
    Result = Data.define(:time, :other_time, :other_branch)

    def self.call(...) = new(...).call

    # `action`: :create, :update, :publish, :unpublish or :destroy. `time`: the AvailabilityRule, nil for a new one. `input`: the
    # form, only to create and update.
    def initialize(provider:, action:, time: nil, input: nil) = (@provider, @action, @time, @input = provider, action, time, input)

    # Reads again when something changed between the read and the save.
    def call
      attempts = 0
      begin
        attempts += 1
        change
      rescue *SOMEONE_ELSE_SAVED
        raise ApiError.new(409, "schedule changed, try again") if attempts == ATTEMPTS

        @provider.reload # loaded with the page, so either may be what changed
        @time &&= AvailabilityRule.find_by(id: @time.id) || raise(ApiError.new(404, "weekly time not found"))
        retry
      end
    end

    private

    def change
      # Load
      asked = @input || @time
      context = WeeklyTimeContext.load(provider_id: @provider.id, coach_id: asked.coach_id, branch_id: asked.branch_id, time_id: @time&.id,
                                       offers_group: offers_group?, coach_times: !%i[unpublish destroy].include?(@action), now: Time.current,
                                       academy: @provider.kind == "academy", no_coach: @provider.kind == "academy" && @provider.schedule_by != "coach",
                                       set_with: @input&.set_with || [], start: new_start)
      week = ProviderApp::WeeklyTimesDto.new(context, provider: @provider, user: nil)
      time = week.times.find { _1.id == @time.id } if @time
      raise Changed if time && !@input && other_place?(time)

      # Decide
      WeeklyTimeRulesValidator.call!(week, @action, time: time, input: @input)
      allowed = ProviderApp::AcademyService.new(week).allowed
      times = ProviderApp::WeeklyTimeService.new(week).change_one(@action, time: time, input: @input, allowed: allowed)
      sessions = ProviderApp::SessionService.new(week).follow(times.steps)

      # Save
      ProviderApp::WeeklyTimesWriter.save!(ProviderApp::WeeklyTimesMapper.call(week, times, sessions))

      saved = times.all.find { _1.id == time.id } if time
      saved = times.added.sole if @action == :create
      other = saved && ProviderApp::CoachService.new(week).other_time_at(saved, times.all)
      Result.new(time: saved, other_time: other, other_branch: other && week.branch_of(other))
    end

    # One start per time (S-Q3): the weekday and start a time is added at, or moved to with its branch; nil when it stays.
    def new_start
      return unless @input

      start = [ @input.weekday, @input.from ]
      start if @time.nil? || [ @time.branch_id, @time.weekday, (@time.start_time.hour * 60) + @time.start_time.min ] != [ @input.branch_id, *start ]
    end

    def offers_group? = @input ? @input.group? && @input.published : @action == :publish && @time.kind == "group"

    # Somebody gave it another coach, branch or type since the page read it, so the wrong things were loaded.
    def other_place?(time) = [ time.coach_id, time.branch_id, time.kind ] != [ @time.coach_id, @time.branch_id, @time.kind ]
  end
end
