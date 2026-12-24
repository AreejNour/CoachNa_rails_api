module ProviderApp
  # A4: an academy timetabled per academy enters each weekly time once, and it is kept as one linked copy per open branch
  # (availability_rules.timetable_id, decision A4-Q1, owner 2026-12-23). The times are decided once, at one branch
  # (WeeklyTimesDto#template, WeeklyTimeService as for any branch), then copied here to every branch: each copy is a normal weekly
  # time of its branch, with its own sessions and seats. Decides only: no query.
  class AcademyTimetableService
    WeeklyTime = WeeklyTimesDto::WeeklyTime

    # `week`: the academy-wide WeeklyTimesDto (every copy, the open branches).
    def initialize(week) = @week = week

    # The request as the template branch reads it: no branch becomes that branch, and each time asked for (by any of its copies
    # or by its timetable id) becomes its representative. An id that is none of them stays, and is not found.
    def template_input(input)
      at = @week.template_branch_id
      groups = input.groups.map do |group|
        # Sets: each session's rows too. The copies of a set at every branch share its set id, so the set id needs no change.
        sessions = group.sessions&.map { |part| part.with(time_ids: part.time_ids.map { representative_id(_1) }) }
        group.with(branch_id: at, time_ids: group.time_ids.map { representative_id(_1) }, sessions: sessions)
      end
      input.with(week: input.week&.with(branch_id: at), groups: groups)
    end

    # The template's plan, done at every open branch: one WeeklyTimeService::Plan for SessionService and the mapper. A time
    # added gets a new timetable id and a copy at each open branch; a change is the same change on each copy (a branch that
    # has none gets one); a delete deletes every copy, also at a hidden branch. A hidden branch's copies are otherwise left as
    # they are (stopped when it was hidden; FillBranchTimetableOrchestrator brings them up to date when it opens).
    def spread(plan)
      before = @week.times.index_by(&:id)
      steps = plan.steps.flat_map { |what, facts| copied_steps(what, facts) }
      deleted = plan.deleted.flat_map { all_copies(_1) }
      changed, added = plan.all.flat_map { at_open_branches(_1) }.partition { before.key?(_1.id) }
      changed.select! { before[_1.id] != _1 }
      # A copy missing at an open branch of a time this save didn't touch is added with its sessions too.
      named = steps.filter_map { |_, facts| facts[:time]&.id }.to_set
      steps += added.reject { named.include?(_1.id) }.map { [ :added, { time: _1 } ] }
      gone = (deleted + changed).to_set(&:id)
      kept = @week.times.reject { gone.include?(_1.id) }
      # A4 review: a new session length of the private week is every open branch's (WeeklyTimesMapper.academy_wide).
      WeeklyTimeService::Plan.new(added: added, changed: changed, deleted: deleted, all: kept + changed + added, branch_minutes: plan.branch_minutes, steps: steps)
    end

    # A4 Task 6: what a branch (new, or open again) gets of the timetable: a copy of each academy-wide time as it is at the open
    # branches, or its own stopped copy brought up to date and started again. Each as an `added` or `started` step, so that
    # SessionService makes its sessions from the next start on.
    def copies_for(branch_id)
      others = @week.active_branch_ids - [ branch_id ]
      shown = @week.timetable.filter_map { |id, copies| others.lazy.filter_map { copies[_1] }.first&.then { [ id, _1 ] } }
      plan_steps = shown.map do |timetable_id, time|
        own = @week.timetable[timetable_id][branch_id]
        copy = time.with(id: own&.id || SecureRandom.uuid, branch_id: branch_id, version: own&.version, timetable_id: timetable_id)
        [ own ? :started : :added, copy ]
      end
      added, started = plan_steps.partition { _1.first == :added }.map { |list| list.map(&:last) }
      WeeklyTimeService::Plan.new(added: added, changed: started, deleted: [], all: added + started, branch_minutes: nil,
                                  steps: plan_steps.map { |what, copy| [ what, { time: copy } ] })
    end

    private

    def representative_id(id)
      copy = (@times_by_id ||= @week.times.index_by(&:id))[id]
      timetable_id = copy ? copy.timetable_id : id
      @week.representatives[timetable_id]&.id || id
    end

    # The timetable id of a time of the template: its representative's, or a new one for a time just added.
    def timetable_of(time)
      @timetable_ids ||= @week.representatives.to_h { |timetable_id, copy| [ copy.id, timetable_id ] }
      @timetable_ids[time.id] ||= SecureRandom.uuid
    end

    # The time as it is at a branch: that branch's copy (a new one where it has none).
    def at(time, branch_id)
      timetable_id = timetable_of(time)
      own = @week.timetable.dig(timetable_id, branch_id)
      @new_ids ||= {}
      id = own&.id || (@new_ids[[ timetable_id, branch_id ]] ||= SecureRandom.uuid)
      time.with(id: id, branch_id: branch_id, version: own&.version, timetable_id: timetable_id)
    end

    def at_open_branches(time) = @week.active_branch_ids.map { at(time, _1) }

    # Deleting reaches the copies at hidden branches too.
    def all_copies(time) = @week.timetable.fetch(timetable_of(time), {}).values

    # One step of the template, once per branch; the times it names become that branch's copies.
    def copied_steps(what, facts)
      branches = what == :deleted ? all_copies(facts[:time]).map(&:branch_id) : @week.active_branch_ids
      branches.map { |branch_id| [ what, facts.transform_values { copied(_1, branch_id) } ] }
    end

    def copied(value, branch_id)
      case value
      when WeeklyTime then at(value, branch_id)
      when Array then value.map { copied(_1, branch_id) }
      else value
      end
    end
  end
end
