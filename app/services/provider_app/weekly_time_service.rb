module ProviderApp
  # Decides the weekly times: which are added, changed and deleted. It never looks at sessions: what happens to each time is
  # noted in order (`steps`), and SessionService does the same to their sessions.
  class WeeklyTimeService
    WeeklyTime = WeeklyTimesDto::WeeklyTime
    # `all`: every weekly time as it is after the save. `branch_minutes`: the branch's new session length, nil when it stays.
    # `steps`: [[what happened, facts]]; each is a method of SessionService. The facts are the times as they were then.
    Plan = Data.define(:added, :changed, :deleted, :all, :branch_minutes, :steps)

    def initialize(week) = @week = week

    # Changing who the place is for (ChangePlaceAudienceOrchestrator): every loaded weekly time, all of a type no longer offered,
    # takes the first one offered, in id order; then the place's other sessions follow (SessionService#place_types_changed).
    def retype(audiences)
      changed = @week.times.sort_by(&:id).map { _1.with(audience: audiences.first) }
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

      input.deleted_time_ids.each { delete(@times[_1]) }
      save_week(input.week, hours_taken) if input.week
      input.groups.reject(&:deleted?).each { save_group(_1) }

      plan_since(before, branch_minutes: new_branch_minutes(input.week))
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

    # What the form doesn't send stays as `now` has it. A new time gets the type the place starts with.
    def form_facts(input, now = nil)
      facts = input.to_h.slice(:branch_id, :coach_id, :kind, :weekday, :from, :to, :capacity, :note, :published)
      members = input.group? ? input.member_seats : 0
      facts[:member_seats] = members if members
      asked = input.audience || ProviderAudience.default_for(@week.provider)
      keeps_type = now && input.audience.nil? && ProviderAudience.only(@week.provider).nil?
      { **facts, audience: keeps_type ? now.audience : @allowed.audience(asked), sport_id: @allowed.sport(@week.sport_id_of!(input.sport), current: now&.sport_id) }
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
      sport = @allowed.kept_sport(@week.sport_id_of!(value_at(asked.range_sports, time.weekday, time.from)), current: time.sport_id)
      time = save(time.with(sport_id: sport), :given_other_sport) if sport != time.sport_id
      save(time.with(published: free), free ? :started : :stopped) if free != time.published
    end

    # An hour takes its type and sport from the range it is in, else from the deleted time it starts in.
    def add_private(asked, weekday, from, to, free, replaced:)
      was = replaced.find { _1.weekday == weekday && _1.from <= from && from < _1.to }
      add(branch_id: asked.branch_id, coach_id: asked.coach_id, kind: "private", weekday: weekday, from: from, to: to, published: free,
          audience: @allowed.audience(value_at(asked.range_audiences, weekday, from) || was&.audience || asked.audience),
          sport_id: @allowed.sport(@week.sport_id_of!(value_at(asked.range_sports, weekday, from)), current: was&.sport_id, required: was.nil?))
    end

    # One group: its time on each ticked day is changed or added, and those on other days go.
    def save_group(asked)
      left = asked.time_ids.map { @times.fetch(_1) }
      sport_now = left.first&.sport_id
      saved = asked.weekdays.map do |weekday|
        time = left.find { _1.weekday == weekday }
        left.delete(time)
        time ? change_group(time, asked) : add(**group_facts(asked), kind: "group", weekday: weekday, published: true, sport_id: @allowed.sport(@week.sport_id_of!(asked.sport), current: sport_now))
      end
      left.each { delete(_1) }

      offered = saved.select(&:published)
      note(:groups_saved, groups: offered, stopped: stop_private_under(offered), times: @times.values)
    end

    # Saving a stopped group starts it again (its branch was hidden). A gym's keeps its switch.
    def change_group(time, asked)
      changed = time.with(**group_facts(asked), sport_id: @allowed.sport(@week.sport_id_of!(asked.sport), current: time.sport_id), published: @week.gym? ? time.published : true)
      save(changed, :group_changed, other_hour: [ time.from, time.to ] != [ changed.from, changed.to ])
    end

    def group_facts(asked)
      { branch_id: asked.branch_id, coach_id: asked.coach_id, from: asked.from, to: asked.to, audience: @allowed.audience(asked.audience),
        capacity: asked.seats - asked.member_seats, member_seats: asked.member_seats }
    end

    # A coach can't have private time and a group at the same hour, at any branch: the private time stops being offered.
    def stop_private_under(groups)
      under = @times.values.select { |time| time.private? && time.published && @week.of_coach?(time) && groups.any? { _1.same_hour?(time) } }
      under.map { save(_1.with(published: false), :stopped, told: false) }
    end

    def private_times_here = @times.values.select { _1.private? && _1.branch_id == @week.branch.id && @week.of_coach?(_1) }
    def value_at(ranges, weekday, from) = ranges.find { |day, start, finish, _| day == weekday && start <= from && from < finish }&.last
    def new_branch_minutes(asked) = (asked.session_minutes if asked && asked.session_minutes != @week.branch.session_minutes)

    def add(**facts) = save(WeeklyTime.new(id: SecureRandom.uuid, **facts), :added)

    def save(time, what, **facts)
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
