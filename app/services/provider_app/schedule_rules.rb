module ProviderApp
  # The weekly-schedule rules, in one place so the provider API and the admin panel behave the same:
  # academy coach/branch assignment, purge + regenerate of slots, and the same-coach overlap check.
  module ScheduleRules
    module_function

    # Academies only: a coach (nil = the owner) may only get slots at branches they are assigned to.
    def require_assigned!(provider, coach_id, branch_id)
      return unless provider.kind == "academy"

      member = coach_id && provider.gym_users.find_by(id: coach_id)
      return if ProviderApp::CoachBranches.assigned?(member, branch_id, provider: provider)

      raise ApiError.new(409, "coach not at this branch")
    end

    # `sport_now`: the sport of the time this one continues, used when none was asked for; with
    # `sport_required: false` it may stay undecided. With `over_held: false` the caller runs cancel_over_held!.
    def create!(provider, attrs, sport_now: nil, sport_required: true, over_held: true)
      BranchHiding.require_open!(provider, provider.branches.find_by(id: attrs[:branch_id])) if attrs[:published]
      attrs = force_audience(provider, attrs, creating: true)
      require_assigned!(provider, attrs[:coach_id], attrs[:branch_id])
      attrs = attrs.merge(sport: ProviderApp::SessionSport.for_session(provider, attrs[:coach_id], attrs[:sport],
                                                                           current: sport_now, required: sport_required))
      AvailabilityRule.transaction do
        rule = provider.availability_rules.create!(attrs)
        ProviderApp::SlotGenerator.materialize_rule(rule)
        cancel_over_held!(provider, [ rule ]) if over_held
        rule
      end
    end

    def update!(provider, rule, attrs, over_held: true)
      BranchHiding.require_open!(provider, provider.branches.find_by(id: attrs[:branch_id] || rule.branch_id)) if attrs.fetch(:published, rule.published)
      attrs = force_audience(provider, attrs)
      if attrs[:branch_id] != rule.branch_id || attrs[:coach_id] != rule.coach_id
        require_assigned!(provider, attrs[:coach_id], attrs[:branch_id])
      end
      attrs = attrs.merge(sport: ProviderApp::SessionSport.for_session(provider, attrs[:coach_id], attrs[:sport], current: rule.sport))
      AvailabilityRule.transaction do
        ProviderApp::SlotGenerator.lock_rule!(rule)
        ProviderApp::SlotGenerator.purge_future_open(rule, keep_moved: true)
        rule.update!(attrs)
        ProviderApp::SlotGenerator.settle_kept!(rule)
        ProviderApp::SlotGenerator.materialize_rule(rule)
        cancel_over_held!(provider, [ rule ]) if over_held
        ProviderApp::SessionSport.apply_to_slots!(rule)
        sync_booked_seats!(rule)
      end
      rule
    end

    # The weekly group's seats also apply to its upcoming sessions that already have bookings, never under what
    # is booked. Sessions left at an old time, and those closed for another audience, stay as they are.
    def sync_booked_seats!(rule)
      return unless rule.kind == "group" && rule.published

      rule.session_slots.upcoming.open.where("booked_count > 0").where(audience: rule.audience).order(:id).lock.each do |slot|
        next unless ProviderApp::SlotGenerator.on_time?(rule, slot) || slot.rescheduled_at

        seats = [ rule.capacity, slot.booked_count ].max
        slot.update!(capacity: seats) if slot.capacity != seats
      end
    end

    # A coach can't have private time and a group at the same hour: the private weekly sessions under these
    # groups stop being offered (booked ones stay). Returns how many closed and the ids of the booked ones that remain.
    def close_private_under!(provider, groups, coach_ids)
      private_rules = provider.availability_rules.where(kind: "private", published: true, coach_id: coach_ids).to_a
      closing = private_rules.select do |rule|
        groups.any? do |g|
          g.weekday == rule.weekday && seconds(g.start_time) < seconds(rule.end_time) && seconds(rule.start_time) < seconds(g.end_time)
        end
      end
      closing.each { |rule| set_published!(provider, rule, false) }
      { closed: closing.size, booked: booked_future(closing).pluck(:id) }
    end

    # A weekly group can't take an hour its coach (at any branch; nil = the owner) is booked or being paid for:
    # its empty sessions there are cancelled, as slots#destroy does, so they don't come back by themselves.
    # Another weekly group's own session doesn't count: groups side by side are the place's choice. Gyms run
    # classes in parallel. Returns the ids of the sessions that were in the way, without the groups' own.
    def cancel_over_held!(provider, rules)
      groups = rules.select { _1.kind == "group" && _1.published }
      return [] if provider.kind == "gym" || groups.empty?

      in_the_way = Hash.new do |h, ids|
        h[ids] = provider.session_slots.upcoming.open.held.where(coach_id: ids).includes(:rule).reject { weekly_group?(_1) }
      end
      blocked = []
      cancelling = groups.flat_map do |rule|
        held = in_the_way[same_coach_ids(provider, rule.coach_id)]
        next [] if held.empty?

        empty = rule.session_slots.upcoming.open.where(booked_count: 0, rescheduled_at: nil, coach_changed_at: nil).order(:id).lock
        empty.select do |slot|
          over = held.select { _1.id != slot.id && _1.starts_at < slot.ends_at && slot.starts_at < _1.ends_at }
          blocked.concat(over)
          over.any?
        end
      end
      now = Time.current
      SessionSlot.where(id: cancelling.map(&:id)).update_all(status: "cancelled", cancelled_at: now, updated_at: now)
      blocked.uniq.reject { groups.map(&:id).include?(_1.rule_id) }.map(&:id)
    end

    def weekly_group?(slot)
      slot.kind == "group" && slot.rule&.published && slot.rescheduled_at.nil? && ProviderApp::SlotGenerator.on_time?(slot.rule, slot)
    end

    # Distinct future sessions of these rules that still hold an active booking.
    def booked_future_slots(rules)
      rules.empty? ? 0 : booked_future(rules).count
    end

    def booked_future(rules)
      SessionSlot.upcoming.open.where(rule_id: rules.map(&:id)).where(id: Booking.active.select(:slot_id))
    end

    # The owner is both nil and the owner's gym_user id (as SessionList.filter_by_coach).
    def same_coach_ids(provider, coach_id)
      owner_id = provider.owner&.id
      coach_id.nil? || coach_id == owner_id ? [ nil, owner_id ].uniq : [ coach_id ]
    end

    # One type offered: every rule gets it. Several: the one asked for, which must be offered; a new rule
    # without one starts as the default, and an edited rule keeps its own.
    def force_audience(provider, attrs, creating: false)
      return attrs if attrs[:audience].nil? && !creating && ProviderApp::ProviderAudience.only(provider).nil?

      asked = attrs[:audience] || ProviderApp::ProviderAudience.default_for(provider)
      attrs.merge(audience: ProviderApp::ProviderAudience.for_session(provider, asked))
    end

    def destroy!(provider, rule)
      AvailabilityRule.transaction do
        ProviderApp::SlotGenerator.lock_upcoming!(provider)
        ProviderApp::SlotGenerator.lock_rule!(rule)
        ProviderApp::SlotGenerator.purge_future_open(rule)
        ProviderApp::SlotGenerator.settle_kept!(rule, gone: true)
        # Booked (and past) slots outlive the rule: bookings reference them, so detach, never cascade. The start
        # they had in it stays, which tells them from one-off sessions (SessionSlot#reopen_if_offered).
        rule.session_slots.update_all([ "rule_id = NULL, rule_starts_at = COALESCE(rule_starts_at, starts_at), updated_at = ?", Time.current ])
        rule.reload.destroy!
      end
      nil
    end

    def set_published!(provider, rule, value)
      CoachApp::Input.invalid! unless value == true || value == false
      BranchHiding.require_open!(provider, rule.branch) if value
      if value && provider.kind == "academy" && rule.coach_id && provider.gym_users.find_by(id: rule.coach_id)&.status == "removed"
        raise ApiError.new(409, "coach removed")
      end

      AvailabilityRule.transaction do
        ProviderApp::SlotGenerator.lock_rule!(rule)
        rule.update!(published: value)
        ProviderApp::SlotGenerator.purge_future_open(rule, keep_moved: value == true)
        ProviderApp::SlotGenerator.settle_kept!(rule)
        ProviderApp::SlotGenerator.materialize_rule(rule)
        cancel_over_held!(provider, [ rule ])
      end
      rule
    end

    # Another rule of the provider for the same coach (nil = owner) on the same weekday whose time
    # strictly overlaps this one (touching ends are fine), at any branch. First by start time.
    def overlap_for(provider, rule)
      s = seconds(rule.start_time)
      e = seconds(rule.end_time)
      provider.availability_rules
              .where(weekday: rule.weekday, coach_id: rule.coach_id)
              .where.not(id: rule.id)
              .order(:start_time)
              .find { |other| seconds(other.start_time) < e && s < seconds(other.end_time) }
    end

    def seconds(time)
      (time.hour * 3600) + (time.min * 60) + time.sec
    end
  end
end
