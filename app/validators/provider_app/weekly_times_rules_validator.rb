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
      # Sets: a private coach (and any place but an academy) has one session per time.
      CoachApp::Input.invalid!(:sessions) if !@week.academy? && @input.groups.any?(&:set?)
      sports_known!
      refuse!(409, "schedule not editable in current state") unless @week.provider.week_editable?
      refuse!(404, "branch not found") unless @week.branch
      refuse!(404, "coach not found") unless @input.coach_id.nil? || (@week.coach&.coaches && @week.coach.status != "removed")
      refuse!(404, "not found") unless groups_found?
      # One coach for everything: in some parts nobody (the owner), in others somebody else.
      CoachApp::Input.invalid!(:branch_id) unless @input.own_coach_parts.all? { @week.asks_this_coach?(_1) }
      refuse!(403, "forbidden") unless allowed?
      # A4: a time with no coach needs nobody at the branch.
      refuse!(409, "coach not at this branch") if @week.academy? && @week.calendar? && needs_coach_here? && !@week.coach_works_here?
      refuse!(409, "branch is hidden") if !@week.gym? && offers_times? && @week.branch.status == "hidden"
      coach_once_in_each_set!
      coaches_allowed!
      one_time_at_each_start!
      nil
    end

    private

    # Sets (owner 2026-12-24): one coach can't be in two sessions of a time. `sessionIndex`: the second one, from 0.
    def coach_once_in_each_set!
      @input.groups.each_with_index do |group, index|
        next if group.deleted? || !group.set?

        coaches = group.sessions.map(&:coach_id)
        twice = coaches.each_index.find { |i| coaches[i] && coaches.first(i).include?(coaches[i]) }
        raise ApiError.new(409, "coach twice", details: { index: index, sessionIndex: twice }) if twice
      end
    end

    # Each coach put on a time as sent (a set's session; per branch or per academy any time's) is one of the place's who may take
    # clients at its sport (A3 coach_takes_clients) and, at one branch, works there; one who stays on their own time needn't.
    def coaches_allowed!
      @input.groups.each do |group|
        next if group.deleted? || !(group.set? || @input.no_coach?)

        group.parts.each do |part|
          next if part.coach_id.nil?

          check = @week.coach_check(part.coach_id, group.sport)
          refuse!(404, "coach not found") if check.nil?
          refuse!(409, "coach cannot take clients") unless check["takes"]
          refuse!(409, "coach not at this branch") if !@input.academy? && !check["here"] && coach_changes?(group, part)
        end
      end
    end

    def coach_changes?(group, part)
      times = @week.times.select { part.time_ids.include?(_1.id) }
      group.weekdays.any? { |weekday| times.find { _1.weekday == weekday }&.coach_id != part.coach_id }
    end

    # One start per time (owner 2026-12-24, S-Q3: the same start only; 5:00 and 5:30 may overlap): a weekly time can't start at a
    # branch, weekday and start of another one that isn't in its set. What this save names is where it puts it; what it deletes
    # is gone. A private hour stopped under a group (stop_private_under) isn't offered, so it takes no start; nor does one of the
    # private week sent (it is decided again, and gives way to a group at its hour). `index`: the entry refused.
    def one_time_at_each_start!
      named = @input.time_ids.to_set
      others = (@week.times + @week.same_start).uniq(&:id).reject do |time|
        named.include?(time.id) || (time.private? && (!time.published || (@input.week && @week.of_coach?(time) && time.branch_id == @week.branch.id)))
      end
      seen = {}
      @input.groups.each_with_index do |group, index|
        next if group.deleted?

        group.weekdays.each do |weekday|
          key = [ group.branch_id, weekday, group.from ]
          taken = seen.key?(key) || others.any? do |time|
            [ time.branch_id, time.weekday, time.from ] == key && !(group.set_id && time.set_id == group.set_id)
          end
          raise ApiError.new(409, "start taken", details: { index: index }) if taken

          seen[key] = index
        end
      end
    end

    # Every sport key sent is one CoachNa has (a 400 on `sport`, as before), from what the context read.
    def sports_known! = [ *@input.week&.range_sports&.map(&:last), *@input.groups.map(&:sport) ].compact.uniq.each { @week.sport_id_of!(_1) }

    def groups_found? = (@input.time_ids - edited_times.map(&:id)).empty?
    # One start per time: an entry may be a private time too.
    def edited_times = @edited_times ||= @week.times.select { @input.time_ids.include?(_1.id) }

    def allowed?
      [ @week.branch.id, *edited_times.map(&:branch_id) ].uniq.all? { @week.allows?("schedule.manage", _1) } &&
        (!changes_session_minutes? || @week.allows?("branch.edit", @week.branch.id))
    end

    def changes_session_minutes? = @input.week && @input.week.session_minutes != @week.branch.session_minutes
    def offers_times? = @input.week || @input.groups.any? { !_1.deleted? }

    # A group that stays with its coach at its branch may be saved even if the coach has left the branch since.
    def needs_coach_here?
      @input.week || @input.groups.reject(&:set?).any? do |group|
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
