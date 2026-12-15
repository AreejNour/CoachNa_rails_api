module ProviderApp
  # Saves a coach's working-hours week at one branch in one transaction: keeps the rules that already
  # match a session piece, destroys the others, creates the missing ones. Group rules are never touched.
  # Booked sessions survive (ScheduleRules.destroy! detaches them); they are only counted.
  module WeekSave
    module_function

    # attrs: the result of WeekPlan.parse. Returns { rules:, kept_booked: }.
    def call(provider:, attrs:)
      branch = attrs[:branch]
      coach_ids = ProviderApp::ScheduleRules.same_coach_ids(provider, attrs[:coach_id])
      ranges = attrs[:range_audiences] || []
      sports = attrs[:range_sports] || []
      taught = ProviderApp::SessionSport.choices(provider, attrs[:coach_id])
      BranchHiding.require_open!(provider, branch)
      kept_booked = 0

      AvailabilityRule.transaction do
        ProviderApp::SlotGenerator.lock_upcoming!(provider) # documented lock order: slots first, then the weekly times, then the branch
        mine = provider.availability_rules.where(branch_id: branch.id, kind: "private", coach_id: coach_ids)
        mine.order(:id).lock.pluck(:id) # then the weekly times (see SlotGenerator.lock_rule!)
        # Serialises concurrent saves of the same branch. NO KEY: the Node job that adds weekly sessions holds a
        # weekly time while it refers to the branch, and a full lock here could deadlock with it.
        branch.lock!("FOR NO KEY UPDATE")
        branch.update!(session_minutes: attrs[:session_minutes]) if branch.session_minutes != attrs[:session_minutes]

        existing = mine.to_a
        plan = WeekPlan.diff(existing, WeekPlan.pieces(attrs[:days], attrs[:session_minutes]),
                             busy: attrs[:busy], clashes: clashes(provider, branch, coach_ids))

        losing = plan[:destroy] + plan[:keep].filter_map { |rule, published| rule if rule.published && !published }
        kept_booked = ProviderApp::ScheduleRules.booked_future_slots(losing)

        legacy = plan[:destroy].map { |rule| [ rule.weekday, minutes(rule.start_time), minutes(rule.end_time), rule.audience, rule.sport ] }
        plan[:destroy].each { |rule| ProviderApp::ScheduleRules.destroy!(provider, rule) }
        plan[:keep].each do |rule, published|
          change_audience!(provider, rule, value_in(ranges, rule.weekday, minutes(rule.start_time)))
          change_sport!(rule, taught, value_in(sports, rule.weekday, minutes(rule.start_time)))
          ProviderApp::ScheduleRules.set_published!(provider, rule, published) if rule.published != published
        end
        plan[:create].each do |weekday, start_min, end_min, published|
          was = legacy.find { |w, s, e| w == weekday && s <= start_min && start_min < e } || []
          audience = value_in(ranges, weekday, start_min) || was[3] || attrs[:audience]
          ProviderApp::ScheduleRules.create!(provider, {
            branch_id: branch.id, coach_id: attrs[:coach_id], kind: "private", weekday: weekday,
            start_time: clock(start_min), end_time: clock(end_min), audience: audience,
            sport: value_in(sports, weekday, start_min), published: published
          }, sport_now: was[4], sport_required: was.empty?)
        end
        cancel_slots_over_booked(provider, existing_rule_ids(provider, branch, coach_ids), coach_ids)
      end

      rules = provider.availability_rules.where(branch_id: branch.id, kind: "private", coach_id: coach_ids).order(:weekday, :start_time)
      { rules: rules, kept_booked: kept_booked }
    end

    # What the range holding this start says (who it is for, its sport); nil when it doesn't say, and the piece keeps its own.
    def value_in(ranges, weekday, start_min)
      ranges.find { |w, s, e, _| w == weekday && s <= start_min && start_min < e }&.last
    end

    # A kept session handed to other people: its empty slots are made again; booked ones keep theirs.
    def change_audience!(provider, rule, audience)
      return if audience.nil? || audience == rule.audience

      ProviderApp::SlotGenerator.purge_future_open(rule, keep_moved: true)
      rule.update!(audience: ProviderApp::ProviderAudience.for_session(provider, audience))
      ProviderApp::SlotGenerator.settle_kept!(rule)
      ProviderApp::SlotGenerator.materialize_rule(rule)
    end

    # A kept session's empty slots follow its new sport; booked ones keep theirs, and get one if they had none.
    def change_sport!(rule, taught, asked)
      sport = ProviderApp::SessionSport.pick(taught, asked, current: rule.sport, required: false)
      return if sport == rule.sport

      rule.update!(sport: sport)
      ProviderApp::SessionSport.apply_to_slots!(rule)
    end

    # A new or kept open slot must never overlap a session of the same coach (any branch) that is booked or being paid for:
    # cancel it, as slots#destroy does, so re-materialising does not bring it back.
    def cancel_slots_over_booked(provider, rule_ids, coach_ids)
      overlapping_booked = SessionSlot.sanitize_sql_array([ <<~SQL.squish, provider.id, Time.current, coach_ids.compact, coach_ids.include?(nil) ])
        EXISTS (SELECT 1 FROM session_slots booked
                WHERE booked.provider_id = ? AND booked.starts_at >= ? AND booked.status = 'open'
                  AND (booked.coach_id IN (?) OR (? AND booked.coach_id IS NULL))
                  AND booked.id IN (SELECT slot_id FROM bookings WHERE status IN ('booked', 'pending_payment'))
                  AND booked.starts_at < session_slots.ends_at AND session_slots.starts_at < booked.ends_at)
      SQL
      provider.session_slots.upcoming.open.where(rule_id: rule_ids).where.not(id: Booking.select(:slot_id))
              .where(overlapping_booked)
              .update_all(status: "cancelled", updated_at: Time.current)
    end

    def existing_rule_ids(provider, branch, coach_ids)
      provider.availability_rules.where(branch_id: branch.id, kind: "private", coach_id: coach_ids).pluck(:id)
    end

    # Published times that take the coach's hour: anything at another branch, and groups at this one.
    def clashes(provider, branch, coach_ids)
      published = provider.availability_rules.where(published: true, coach_id: coach_ids)
      published.where.not(branch_id: branch.id).or(published.where(kind: "group")).map do |rule|
        [ rule.weekday, minutes(rule.start_time), minutes(rule.end_time) ]
      end
    end

    def minutes(time) = (time.hour * 60) + time.min

    def clock(total) = format("%02d:%02d", total / 60, total % 60)

    private_class_method :cancel_slots_over_booked, :existing_rule_ids, :value_in, :change_audience!, :change_sport!, :clashes, :minutes, :clock
  end
end
