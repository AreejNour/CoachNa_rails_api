module ProviderApp
  # A coach's (or the academy owner's) weekly times at one branch are saved: private week, groups, and the sessions of the
  # next 8 weeks that follow from them. Everything is saved or nothing is.
  class SaveWeeklyTimesOrchestrator
    ATTEMPTS = 3
    SOMEONE_ELSE_SAVED = [ WeeklyTimesWriter::Changed, ActiveRecord::Deadlocked, ActiveRecord::SerializationFailure ].freeze
    # `sport_keys`: sport id => key, for the answer.
    Result = Data.define(:times, :kept_booked, :closed_private, :booked_private, :sport_keys)

    def self.call(...) = new(...).call

    def initialize(provider:, user:, input:) = (@provider, @user, @input = provider, user, input)

    # Reads again when something changed between the read and the save.
    def call
      attempts = 0
      begin
        attempts += 1
        @input.academy? ? save_academy : save
      rescue *SOMEONE_ELSE_SAVED
        raise ApiError.new(409, "schedule changed, try again") if attempts == ATTEMPTS

        @provider.reload # loaded at login, so it may be what changed
        retry
      end
    end

    private

    # Sets: what the save's one more read looks up (WeeklyTimesContext::SETS_SQL): the starts of the times saved, the sets named,
    # and the coaches put on times. Nil when no time is saved (the private week alone): no read.
    def sets_asked
      groups = @input.groups
      return if groups.empty?

      starts = groups.reject(&:deleted?).flat_map { |group| group.weekdays.map { [ _1, format("%02d:%02d", group.from / 60, group.from % 60) ] } }.uniq
      { starts: starts, set_ids: groups.filter_map(&:set_id).uniq, coaches: @input.named_coaches }
    end

    def save
      # Load
      context = WeeklyTimesContext.load(provider_id: @provider.id, user_id: @user.id, coach_id: @input.coach_id, branch_id: @input.branch_id,
                                        time_ids: @input.time_ids, now: Time.current, academy: @provider.kind == "academy", no_coach: @input.no_coach?, sets: sets_asked)
      week = WeeklyTimesDto.new(context, provider: @provider, user: @user)

      # Decide
      WeeklyTimesRulesValidator.call!(week, @input)
      allowed = AcademyService.new(week).allowed
      taken = CoachService.new(week).hours_taken(without: @input.deleted_time_ids)
      times = WeeklyTimeService.new(week).plan(@input, allowed: allowed, hours_taken: taken)
      sessions = SessionService.new(week).follow(times.steps)

      # Save
      WeeklyTimesWriter.save!(WeeklyTimesMapper.call(week, times, sessions))

      saved = times.saved_ids.to_set
      Result.new(times: times.all.select { _1.branch_id == week.branch.id && (week.of_coach?(_1) || saved.include?(_1.id)) },
                 kept_booked: sessions.kept_booked, closed_private: sessions.closed_private, booked_private: sessions.booked_private,
                 sport_keys: week.sport_keys)
    end

    # A4: the academy-wide timetable. Decided once at one branch (the template), then copied to every open branch.
    def save_academy
      # Load
      context = WeeklyTimesContext.load_academy(provider_id: @provider.id, user_id: @user.id, time_ids: @input.time_ids, whole_week: !@input.week.nil?, now: Time.current,
                                                coaches: @input.named_coaches)
      academy = WeeklyTimesDto.new(context, provider: @provider, user: @user)

      # Decide
      WeeklyTimesRulesValidator.academy_wide!(academy)
      copies = AcademyTimetableService.new(academy)
      template, input = academy.template, copies.template_input(@input)
      WeeklyTimesRulesValidator.call!(template, input)
      decided = WeeklyTimeService.new(template).plan(input, allowed: AcademyService.new(template).allowed, hours_taken: [])
      times = copies.spread(decided)
      sessions = SessionService.new(academy).follow(times.steps)

      # Save
      WeeklyTimesWriter.save!(WeeklyTimesMapper.academy_wide(academy, times, sessions))

      Result.new(times: times.all.select { _1.branch_id == academy.template_branch_id }, kept_booked: sessions.kept_booked, closed_private: sessions.closed_private,
                 booked_private: sessions.booked_private, sport_keys: academy.sport_keys)
    end
  end
end
