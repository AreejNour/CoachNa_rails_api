module ProviderApp
  # Saves several weekly times of one coach at one branch in one transaction: the private week (see WeekSave)
  # and any number of groups (see GroupSave). Either everything is saved or nothing is.
  module SessionsSave
    MAX_GROUPS = 20

    module_function

    # Returns { branch:, coach_id:, week:, groups: } with each part parsed; `week` is nil when it isn't sent.
    def parse(params, provider:)
      raw_groups = params[:groups] || []
      CoachApp::Input.invalid!(:groups) unless raw_groups.is_a?(Array) && raw_groups.size <= MAX_GROUPS && raw_groups.all? { _1.respond_to?(:key?) }
      CoachApp::Input.invalid!(:week) unless params[:week].nil? || params[:week].respond_to?(:key?)
      CoachApp::Input.invalid! if params[:week].nil? && raw_groups.empty?

      week = params[:week] && WeekPlan.parse(params[:week], provider: provider)
      groups = raw_groups.map { GroupSave.parse(_1, provider: provider) }
      places = [ week, *groups ].compact.map { [ _1[:branch], ScheduleRules.same_coach_ids(provider, _1[:coach_id]) ] }.uniq
      CoachApp::Input.invalid!(:branch_id) if places.size > 1

      ids = groups.flat_map { _1[:existing].map(&:id) }
      CoachApp::Input.invalid!(:rule_ids) if ids.uniq.size != ids.size

      { branch: places.first.first, coach_id: (week || groups.first)[:coach_id], week: week, groups: groups }
    end

    def call(provider:, input:)
      totals = { kept_booked: 0, closed_private: 0, booked_private: 0 }
      add = ->(result) { totals.each_key { |key| totals[key] += result[key] || 0 } }
      save_group = ->(group) { add.(GroupSave.call(provider: provider, existing: group[:existing], days: group[:days])) }
      removed, kept = input[:groups].partition { _1[:days].empty? }

      AvailabilityRule.transaction do
        SlotGenerator.lock_upcoming!(provider) # documented lock order: slots first
        # WeekSave closes private sessions under a group that is still there, so removed groups go first;
        # a saved group closes the private sessions under it, so those go last.
        removed.each(&save_group)
        add.(WeekSave.call(provider: provider, attrs: input[:week])) if input[:week]
        kept.each(&save_group)
      end

      coach_ids = ScheduleRules.same_coach_ids(provider, input[:coach_id])
      rules = provider.availability_rules.where(branch_id: input[:branch].id, coach_id: coach_ids).order(:weekday, :start_time)
      totals.merge(rules: rules)
    end
  end
end
