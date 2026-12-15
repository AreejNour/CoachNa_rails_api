module ProviderApp
  # Saves one weekly group class on several days in one transaction. `rule_ids` are the days it is on now:
  # ticked days are updated or created, the others removed (no day at all removes the group). Booked sessions
  # survive a removed day or a new time, as everywhere; they are counted so the coach can be told. So are the
  # coach's booked sessions at the group's hour, which the group leaves out (`booked_private`).
  module GroupSave
    SEATS_MAX = AvailabilityRuleParams::CAPACITY_MAX

    module_function

    # Returns { branch:, coach_id:, existing:, days: }; `days` is empty when the group is removed.
    def parse(params, provider:)
      ids = params[:ruleIds] || []
      CoachApp::Input.invalid!(:rule_ids) unless ids.is_a?(Array) && ids.all?(String)
      existing = provider.availability_rules.where(id: ids, kind: "group").to_a
      raise ApiError.new(404, "not found") if existing.size != ids.uniq.size

      weekdays = params[:weekdays]
      CoachApp::Input.invalid!(:weekday) unless weekdays.is_a?(Array) && weekdays.uniq.size == weekdays.size
      CoachApp::Input.invalid!(:weekday) if weekdays.empty? && existing.empty?

      seats = params[:seats]
      members = params[:memberSeats] || 0
      CoachApp::Input.invalid!(:capacity) unless seats.is_a?(Integer) && seats.between?(1, SEATS_MAX)
      CoachApp::Input.invalid!(:member_seats) unless members.is_a?(Integer) && members.between?(0, seats)

      # The single-rule checks (branch, coach, time, audience), once per day; 0 stands in when no day is left.
      days = (weekdays.presence || [ 0 ]).map do |weekday|
        AvailabilityRuleParams.parse({ branchId: params[:branchId], coachId: params[:coachId], kind: "group", weekday: weekday,
                                       startTime: params[:startTime], endTime: params[:endTime], audience: params[:audience],
                                       capacity: seats - members, memberSeats: members, sport: params[:sport] }.with_indifferent_access, provider: provider)
      end
      { branch: provider.branches.find(days.first[:branch_id]), coach_id: days.first[:coach_id], existing: existing, days: weekdays.empty? ? [] : days }
    end

    def call(provider:, existing:, days:)
      # Saving a group that was stopped (its branch was hidden) starts it again. A gym's keeps its switch.
      days = days.map { _1.merge(published: true) } unless provider.kind == "gym"
      AvailabilityRule.transaction do
        ProviderApp::SlotGenerator.lock_upcoming!(provider)
        left = existing.group_by(&:weekday)
        moved = []
        saved = days.map do |attrs|
          if (rule = left[attrs[:weekday]]&.shift)
            moved << rule.id if time_changes?(rule, attrs)
            ProviderApp::ScheduleRules.update!(provider, rule, attrs, over_held: false)
          else
            ProviderApp::ScheduleRules.create!(provider, attrs.merge(published: true), sport_now: existing.first&.sport, over_held: false)
          end
        end
        removed = left.values.flatten
        kept = ProviderApp::ScheduleRules.booked_future_slots(removed) + booked_off_time(saved.select { moved.include?(_1.id) })
        removed.each { ProviderApp::ScheduleRules.destroy!(provider, _1) }

        open_groups = saved.select(&:published)
        over = ProviderApp::ScheduleRules.cancel_over_held!(provider, open_groups)
        under = ProviderApp::ScheduleRules.close_private_under!(provider, open_groups, coach_ids(provider, open_groups))
        { rules: saved, kept_booked: kept, closed_private: under[:closed], booked_private: (over | under[:booked]).size }
      end
    end

    def time_changes?(rule, attrs)
      [ rule.start_time.strftime("%H:%M"), rule.end_time.strftime("%H:%M") ] != [ attrs[:start_time], attrs[:end_time] ]
    end

    # After a new time: booked sessions still at the old one.
    def booked_off_time(rules)
      rules.sum do |rule|
        rule.session_slots.upcoming.open.where(id: Booking.active.select(:slot_id)).count do |slot|
          slot.starts_at.in_time_zone(ProviderApp::ScheduleTime::ZONE).strftime("%H:%M") != rule.start_time.strftime("%H:%M")
        end
      end
    end

    def coach_ids(provider, groups)
      groups.flat_map { ProviderApp::ScheduleRules.same_coach_ids(provider, _1.coach_id) }.uniq
    end

    private_class_method :time_changes?, :booked_off_time, :coach_ids
  end
end
