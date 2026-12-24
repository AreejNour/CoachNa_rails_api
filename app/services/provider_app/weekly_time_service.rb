module ProviderApp
  # Decides the weekly times: which are added, changed and deleted. It never looks at sessions: what happens to each time is
  # noted in order (`steps`), and SessionService does the same to their sessions.
  class WeeklyTimeService
    WeeklyTime = WeeklyTimesDto::WeeklyTime
    # `all`: every weekly time as it is after the save. `branch_minutes`: the branch's new session length, nil when it stays.
    # `steps`: [[what happened, facts]]; each is a method of SessionService. The facts are the times as they were then.
    # `saved_ids`: the times the request's entries saved (a set's are anybody's), for the answer.
    Plan = Data.define(:added, :changed, :deleted, :all, :branch_minutes, :steps, :saved_ids) do
      def initialize(saved_ids: [], **) = super
    end

    def initialize(week) = @week = week

    # Changing who the place is for (ChangePlaceAudienceOrchestrator): every loaded weekly time, all of a type no longer offered,
    # takes the first one offered, in id order; then the place's other sessions follow (SessionService#place_types_changed).
    def retype(audiences)
      changed = @week.times.sort_by(&:id).map do |time|
        # C: an open time keeps the audiences still offered (the first offered when none is).
        choices = time.choices&.then { _1.with(audiences: (_1.audiences & audiences).presence || [ audiences.first ]) }
        allowed_facts(time.with(audience: audiences.first, choices: fixed_or(choices)))
      end
      steps = changed.map { [ :given_other_type, { time: _1 } ] } << [ :place_types_changed, { audiences: audiences } ]
      Plan.new(added: [], changed: changed, deleted: [], all: changed, branch_minutes: nil, steps: steps)
    end

    # Deleting an account (DeleteAccountDto): the weekly times that stop. An owner or private coach stops every one of the
    # place, so the worker makes no more sessions for it; an academy coach stops their own.
    def stop
      @week.weekly_times.select { _1.published && (@week.owner? || _1.coach_id == @week.user.id) }
    end

    # Deleted groups go first, so private time can take their hours; saved groups last, because they take private time's.
    def plan(input, allowed:, hours_taken:)
      before = @week.times.index_by(&:id)
      @times, @allowed, @steps = before.dup, allowed, []
      @named, @saved_ids, @sets = input.time_ids.to_set, Set.new, Set.new

      input.deleted_time_ids.each { delete(@times[_1]) }
      save_week(input.week, hours_taken) if input.week
      input.groups.reject(&:deleted?).each { save_group(_1) }
      tidy_sets

      plan_since(before, branch_minutes: new_branch_minutes(input.week)).with(saved_ids: @saved_ids.to_a)
    end

    # One weekly time, as an admin changes it. `action`: :create, :update, :publish, :unpublish or :destroy. `time`: as it is
    # now. `input`: the form, to create and update.
    def change_one(action, time:, input:, allowed:)
      before = @week.times.index_by(&:id)
      @times, @allowed, @steps = before.dup, allowed, []

      saved = case action
      when :create then add(**form_facts(input))
      when :update then save(time.with(**form_facts(input, time)), :edited)
      when :publish then save(time.with(published: true), :started)
      when :unpublish then save(time.with(published: false), :stopped)
      when :destroy then delete(time) && nil
      end
      note(:groups_saved, groups: [ saved ], stopped: [], times: @times.values) if saved&.group? && saved.published
      plan_since(before)
    end

    private

    def plan_since(before, branch_minutes: nil)
      Plan.new(added: @times.except(*before.keys).values, deleted: before.except(*@times.keys).values,
               changed: @times.values.select { before.key?(_1.id) && before[_1.id] != _1 },
               all: @times.values, branch_minutes: branch_minutes, steps: @steps)
    end

    # What the form doesn't send stays as `now` has it. A new time gets the type the place starts with. D1: so for whole_place and
    # covered too, unlike the coach app's save (plan, range_place), where a flag not sent is false.
    def form_facts(input, now = nil)
      facts = input.to_h.slice(:branch_id, :coach_id, :kind, :weekday, :from, :to, :capacity, :note, :published)
      facts[:coach_id] = @week.coach_of(facts[:coach_id]) # A4: the owner's own carry the owner's id at an academy
      facts[:coach_id] = nil if input.respond_to?(:decide_later) && input.decide_later # sets: "Decide later"
      facts.merge!(admin_set(input)) if now.nil? && input.respond_to?(:set_id) && input.set_id
      %i[whole_place covered].each { |fact| facts[fact] = input.public_send(fact).nil? ? now&.public_send(fact) || false : input.public_send(fact) }
      members = input.group? ? input.member_seats : 0
      facts[:member_seats] = members if members
      asked = input.audience || ProviderAudience.default_for(@week.provider)
      keeps_type = now && input.audience.nil? && ProviderAudience.only(@week.provider).nil?
      facts = { **facts, audience: keeps_type ? now.audience : @allowed.audience(asked), sport_id: @allowed.sport(@week.sport_id_of!(input.sport), current: now&.sport_id) }
      admin_choices(facts, input.respond_to?(:choices) ? input.choices : nil)
    end

    # Sets (S-Q5): a session the admin adds to a time takes the next place in its set (WeeklyTimeRulesValidator checked the rest).
    def admin_set(input)
      places = @times.values.select { _1.set_id == input.set_id }.map(&:set_place)
      { set_id: input.set_id, set_place: places.max.to_i + 1 }
    end

    # C: the admin form's open part. nil keeps what the time has; :fixed makes it today's fixed time; Choices an open one (or
    # several at once), whose one-choice columns are their mirror.
    def admin_choices(facts, asked)
      return facts if asked.nil?

      choices = asked == :fixed ? nil : allowed_choices(asked)
      return facts.merge(choices: nil) if choices.nil?

      facts.merge(choices: choices, kind: choices.kinds.include?("group") ? "group" : "private", audience: OpenTimes.mirror_audience(choices.audiences),
                  capacity: (choices.group_size - facts[:member_seats].to_i if choices.group_size))
    end

    # The private week: times that match an hour of it stay, the others go, and the missing ones are added.
    def save_week(asked, hours_taken)
      left = private_times_here.group_by { [ _1.weekday, _1.from, _1.to ] }
      staying, missing = hours(asked, hours_taken).map { |*hour, free| [ left[hour]&.shift, *hour, free ] }.partition(&:first)
      going = left.values.flatten

      going.each { delete(_1) }
      staying.each { |time, *, free| keep(time, asked, free) }
      missing.each { |_, *hour, free| add_private(asked, *hour, free, replaced: going) }
      note(:week_saved, times: private_times_here)
    end

    # The ranges cut into whole sessions: [[weekday, from, to, free]]. One the coach marked busy, or has no time for, is
    # saved but not offered (not `free`).
    def hours(asked, hours_taken)
      length = asked.session_minutes
      asked.days.flat_map { |weekday, ranges| ranges.flat_map { |from, to| (from..(to - length)).step(length).map { [ weekday, _1, _1 + length ] } } }.sort
           .map do |weekday, from, to|
        taken = hours_taken.any? { |day, start, finish| day == weekday && start < to && from < finish }
        [ weekday, from, to, !taken && asked.busy.exclude?([ weekday, from ]) ]
      end
    end

    def keep(time, asked, free)
      audience = value_at(asked.range_audiences, time.weekday, time.from)
      time = save(time.with(audience: @allowed.audience(audience)), :given_other_type) if audience && audience != time.audience
      # C: what the range leaves open (who it's for, how many at once); its undecided and empty sessions follow (SessionService).
      choices = allowed_choices(value_at(asked.range_open, time.weekday, time.from))
      time = save(time.with(choices: choices, **(choices ? { audience: OpenTimes.mirror_audience(choices.audiences) } : {})), :given_other_type) if choices != time.choices
      sport = @allowed.kept_sport(@week.sport_id_of!(value_at(asked.range_sports, time.weekday, time.from)), current: time.sport_id)
      time = save(time.with(sport_id: sport), :given_other_sport) if sport != time.sport_id
      place = allowed_facts(time.with(**range_place(asked, time.weekday, time.from)))
      time = save(place, :given_other_type) if place != time
      save(time.with(published: free), free ? :started : :stopped) if free != time.published
    end

    # D1: a range says it is a women-only pool, or covered, or not; not saying is not (false, as for a group: the coach app sends
    # the whole week and every group each time). The admin form is the other way round: see form_facts.
    def range_place(asked, weekday, from)
      { whole_place: value_at(asked.range_whole_place, weekday, from) == true, covered: value_at(asked.range_covered, weekday, from) == true }
    end

    # An hour takes its type and sport from the range it is in, else from the deleted time it starts in.
    def add_private(asked, weekday, from, to, free, replaced:)
      was = replaced.find { _1.weekday == weekday && _1.from <= from && from < _1.to }
      choices = allowed_choices(value_at(asked.range_open, weekday, from))
      audience = choices ? OpenTimes.mirror_audience(choices.audiences) : @allowed.audience(value_at(asked.range_audiences, weekday, from) || was&.audience || asked.audience)
      add(branch_id: asked.branch_id, coach_id: @week.coach_of(asked.coach_id), kind: "private", weekday: weekday, from: from, to: to, published: free, **range_place(asked, weekday, from),
          audience: audience, choices: choices,
          sport_id: @allowed.sport(@week.sport_id_of!(value_at(asked.range_sports, weekday, from)), current: was&.sport_id))
    end

    # One time (a group, a private time, or a set of sessions at once): each session's time on each ticked day is changed or
    # added, and those on other days go. Sets: the sessions share a set id (a new one for a new set), in their order; a session
    # of the saved set the request no longer names goes, as any deleted time (its booked sessions stay).
    def save_group(asked)
      set_id = asked.set? ? asked.set_id || SecureRandom.uuid : nil
      drop_unnamed(asked) if asked.set_id
      saved = asked.parts.flat_map { save_part(asked, _1, set_id) }

      offered = saved.select(&:published)
      note(:groups_saved, groups: offered, stopped: stop_private_under(offered.select(&:group?)), times: @times.values)
    end

    def save_part(asked, part, set_id)
      left = part.time_ids.map { @times.fetch(_1) }
      @sets.merge(left.filter_map { [ _1.branch_id, _1.set_id ] if _1.set_id })
      sport_now = left.first&.sport_id
      facts = { **part_facts(asked, part), set_id: set_id, set_place: (part.place if set_id) }
      saved = asked.weekdays.map do |weekday|
        time = left.find { _1.weekday == weekday }
        left.delete(time)
        time ? change_group(time, asked, facts) : add(**facts, weekday: weekday, published: true, sport_id: @allowed.sport(@week.sport_id_of!(asked.sport), current: sport_now))
      end
      left.each { delete(_1) }
      @saved_ids.merge(saved.map(&:id))
      saved
    end

    # The rows of the saved set (at the branches it is at) that no entry of the request names.
    def drop_unnamed(asked)
      branches = [ asked.branch_id, *asked.all_time_ids.filter_map { @times[_1]&.branch_id } ].uniq
      @sets.merge(branches.map { [ _1, asked.set_id ] })
      @times.values.select { _1.set_id == asked.set_id && branches.include?(_1.branch_id) && @week.whole_set?(_1.branch_id, _1.set_id) && !@named.include?(_1.id) }
            .each { delete(_1) }
    end

    # A set left with one session is a time with one session (no set); the others keep their order, numbered from 1 again. Only
    # sets whose every row was loaded (WeeklyTimesDto#whole_set?).
    def tidy_sets
      @sets.select { |branch_id, set_id| @week.whole_set?(branch_id, set_id) }.each do |branch_id, set_id|
        rows = @times.values.select { _1.branch_id == branch_id && _1.set_id == set_id }.sort_by { [ _1.set_place, _1.weekday ] }
        places = rows.map(&:set_place).uniq
        rows.each do |time|
          place = places.index(time.set_place) + 1
          regrouped = places.size == 1 ? time.with(set_id: nil, set_place: nil) : time.with(set_place: place)
          save(regrouped, :regrouped) if regrouped != time
        end
      end
    end

    # Saving a stopped group starts it again (its branch was hidden). A gym's keeps its switch.
    def change_group(time, asked, facts)
      changed = time.with(**facts, sport_id: @allowed.sport(@week.sport_id_of!(asked.sport), current: time.sport_id), published: @week.gym? ? time.published : true)
      save(changed, :group_changed, other_hour: [ time.from, time.to ] != [ changed.from, changed.to ])
    end

    # C: an open time keeps its choices; a group's seats are the group size, less the coach's own members. One start per time: a
    # private time comes as an entry too (no seats). Sets: a session's coach is as sent (nil = Decide later); a time with one
    # session per coach is that week's coach's (the owner's own carry the owner's id, A4).
    def part_facts(asked, part)
      choices = allowed_choices(part.open)
      group = part.kind == "group"
      { branch_id: asked.branch_id, coach_id: asked.set? ? part.coach_id : @week.coach_of(part.coach_id), kind: part.kind, from: asked.from, to: asked.to,
        whole_place: part.whole_place, covered: part.covered,
        audience: choices ? OpenTimes.mirror_audience(choices.audiences) : @allowed.audience(part.audience), choices: choices,
        capacity: (((choices&.group_size || part.seats) - part.member_seats) if group), member_seats: group ? part.member_seats : 0 }
    end

    # C: the choices with only audiences the place offers (each as ProviderAudience gives it: 400 for one it doesn't); nil for a
    # fixed time with one session at once, which is today's weekly time.
    def allowed_choices(choices)
      return if choices.nil?

      fixed_or(choices.with(audiences: choices.audiences.map { @allowed.audience(_1) }.uniq))
    end

    def fixed_or(choices) = (choices unless choices.nil? || (!choices.open? && choices.at_once == 1))

    # A coach can't have private time and a group at the same hour, at any branch: the private time stops being offered.
    def stop_private_under(groups)
      return [] unless @week.calendar? # A4: two times with no coach at one hour are the academy's choice
      under = @times.values.select do |time|
        time.private? && time.published && @week.of_coach?(time) && !@saved_ids.include?(time.id) && groups.any? { _1.same_hour?(time) }
      end
      under.map { save(_1.with(published: false), :stopped, told: false) }
    end

    def private_times_here = @times.values.select { _1.private? && _1.branch_id == @week.branch.id && @week.of_coach?(_1) }
    def value_at(ranges, weekday, from) = ranges.find { |day, start, finish, _| day == weekday && start <= from && from < finish }&.last
    def new_branch_minutes(asked) = (asked.session_minutes if asked && asked.session_minutes != @week.branch.session_minutes)

    def add(**facts) = save(WeeklyTime.new(id: SecureRandom.uuid, **facts), :added)

    # D1: the whole place only for women, covered only for swimming, whatever changed the time (PlaceFacts.allowed).
    def allowed_facts(time)
      time.with(**PlaceFacts.allowed(time.to_h, audience: time.audience, sport_key: @week.sport_key_of(time.sport_id)))
    end

    def save(time, what, **facts)
      time = allowed_facts(time)
      note(what, time: time, **facts)
      @times[time.id] = time
    end

    def delete(time)
      note(:deleted, time: time)
      @times.delete(time.id)
    end

    def note(what, **facts) = @steps << [ what, facts ]
  end
end
