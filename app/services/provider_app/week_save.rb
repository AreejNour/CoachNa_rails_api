module ProviderApp
  # Saves a coach's working-hours week at one branch in one transaction: keeps the rules that already
  # match a session piece, destroys the others, creates the missing ones. Group rules are never touched.
  # Booked sessions survive (ScheduleRules.destroy! detaches them); they are only counted.
  module WeekSave
    module_function

    # attrs: the result of WeekPlan.parse. Returns { rules:, kept_booked: }.
    def call(provider:, attrs:)
      branch = attrs[:branch]
      coach_ids = same_coach_ids(provider, attrs[:coach_id])
      kept_booked = 0

      AvailabilityRule.transaction do
        ProviderApp::SlotGenerator.lock_upcoming!(provider) # documented lock order: slots first, then the branch
        branch.lock! # serialise concurrent saves of the same branch
        branch.update!(session_minutes: attrs[:session_minutes]) if branch.session_minutes != attrs[:session_minutes]

        existing = provider.availability_rules.where(branch_id: branch.id, kind: "private", coach_id: coach_ids).to_a
        plan = WeekPlan.diff(existing, WeekPlan.pieces(attrs[:days], attrs[:session_minutes]),
                             busy: attrs[:busy], clashes: clashes(provider, branch, coach_ids))

        losing = plan[:destroy] + plan[:keep].filter_map { |rule, published| rule if rule.published && !published }
        kept_booked = booked_future_slots(losing)

        legacy = plan[:destroy].map { |rule| [ rule.weekday, minutes(rule.start_time), minutes(rule.end_time), rule.audience ] }
        plan[:destroy].each { |rule| ProviderApp::ScheduleRules.destroy!(provider, rule) }
        plan[:keep].each do |rule, published|
          ProviderApp::ScheduleRules.set_published!(provider, rule, published) if rule.published != published
        end
        plan[:create].each do |weekday, start_min, end_min, published|
          audience = legacy.find { |w, s, e, _| w == weekday && s <= start_min && start_min < e }&.last || attrs[:audience]
          ProviderApp::ScheduleRules.create!(provider, {
            branch_id: branch.id, coach_id: attrs[:coach_id], kind: "private", weekday: weekday,
            start_time: clock(start_min), end_time: clock(end_min), audience: audience, published: published
          })
        end
        cancel_slots_over_booked(provider, existing_rule_ids(provider, branch, coach_ids), coach_ids)
      end

      rules = provider.availability_rules.where(branch_id: branch.id, kind: "private", coach_id: coach_ids).order(:weekday, :start_time)
      { rules: rules, kept_booked: kept_booked }
    end

    # A new or kept open slot must never overlap a booked session of the same coach (any branch):
    # cancel it, as slots#destroy does, so re-materialising does not bring it back.
    def cancel_slots_over_booked(provider, rule_ids, coach_ids)
      overlapping_booked = SessionSlot.sanitize_sql_array([ <<~SQL.squish, provider.id, Time.current, coach_ids.compact, coach_ids.include?(nil) ])
        EXISTS (SELECT 1 FROM session_slots booked
                WHERE booked.provider_id = ? AND booked.starts_at >= ?
                  AND (booked.coach_id IN (?) OR (? AND booked.coach_id IS NULL))
                  AND booked.id IN (SELECT slot_id FROM bookings WHERE status = 'booked')
                  AND booked.starts_at < session_slots.ends_at AND session_slots.starts_at < booked.ends_at)
      SQL
      provider.session_slots.upcoming.open.where(rule_id: rule_ids).where.not(id: Booking.select(:slot_id))
              .where(overlapping_booked)
              .update_all(status: "cancelled", updated_at: Time.current)
    end

    def existing_rule_ids(provider, branch, coach_ids)
      provider.availability_rules.where(branch_id: branch.id, kind: "private", coach_id: coach_ids).pluck(:id)
    end

    # The owner is both nil and the owner's gym_user id (as SessionList.filter_by_coach).
    def same_coach_ids(provider, coach_id)
      owner_id = provider.owner&.id
      coach_id.nil? || coach_id == owner_id ? [ nil, owner_id ].uniq : [ coach_id ]
    end

    def clashes(provider, branch, coach_ids)
      provider.availability_rules.where(published: true, coach_id: coach_ids).where.not(branch_id: branch.id).map do |rule|
        [ rule.weekday, minutes(rule.start_time), minutes(rule.end_time) ]
      end
    end

    # Distinct future slots that still hold an active booking, on the given rules.
    def booked_future_slots(rules)
      return 0 if rules.empty?

      SessionSlot.upcoming.where(rule_id: rules.map(&:id))
                 .where(id: Booking.active.select(:slot_id)).count
    end

    def minutes(time) = (time.hour * 60) + time.min

    def clock(total) = format("%02d:%02d", total / 60, total % 60)

    private_class_method :cancel_slots_over_booked, :existing_rule_ids, :same_coach_ids, :clashes, :booked_future_slots, :minutes, :clock
  end
end
