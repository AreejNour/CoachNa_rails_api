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

    def create!(provider, attrs)
      attrs = force_audience(provider, { audience: "mixed" }.merge(attrs))
      require_assigned!(provider, attrs[:coach_id], attrs[:branch_id])
      AvailabilityRule.transaction do
        rule = provider.availability_rules.create!(attrs)
        ProviderApp::SlotGenerator.materialize_rule(rule)
        rule
      end
    end

    def update!(provider, rule, attrs)
      attrs = force_audience(provider, attrs)
      if attrs[:branch_id] != rule.branch_id || attrs[:coach_id] != rule.coach_id
        require_assigned!(provider, attrs[:coach_id], attrs[:branch_id])
      end
      AvailabilityRule.transaction do
        ProviderApp::SlotGenerator.purge_future_open(rule, keep_moved: true)
        rule.update!(attrs)
        ProviderApp::SlotGenerator.materialize_rule(rule)
      end
      rule
    end

    # A rule's audience must be one the provider offers; anything else becomes its first one.
    # Without an audience (an update keeping the current one) attrs are left alone.
    def force_audience(provider, attrs)
      return attrs unless attrs.key?(:audience)

      attrs.merge(audience: ProviderApp::ProviderAudience.for_session(provider, attrs[:audience]))
    end

    def destroy!(provider, rule)
      AvailabilityRule.transaction do
        ProviderApp::SlotGenerator.lock_upcoming!(provider)
        ProviderApp::SlotGenerator.purge_future_open(rule)
        # Booked (and past) slots outlive the rule: bookings reference them, so detach, never cascade.
        rule.session_slots.update_all(rule_id: nil, updated_at: Time.current)
        rule.reload.destroy!
      end
      nil
    end

    def set_published!(_provider, rule, value)
      CoachApp::Input.invalid! unless value == true || value == false

      AvailabilityRule.transaction do
        rule.update!(published: value)
        ProviderApp::SlotGenerator.purge_future_open(rule, keep_moved: value == true)
        ProviderApp::SlotGenerator.materialize_rule(rule)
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
