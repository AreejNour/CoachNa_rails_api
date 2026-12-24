module ProviderApp
  # The coach's weekly times: the list, and saving them (the private week and groups of one coach at one branch, together).
  class AvailabilityRulesController < BaseController
    # `scope=academy` (A4): the academy-wide timetable, one row per time (its copy at the first open branch that has it, as the
    # save reads it), with `branches`: how many open branches have it.
    def index
      rules = own_rows(current_provider.availability_rules).includes(:sport).order(:created_at).to_a
      rules, branches = academy_wide(rules) if params[:scope] == "academy"
      booked = next_booked(rules)
      render_success({ rules: rules.map { ProviderApp::AvailabilityRuleJson.call(_1, next_booked: booked[_1.id]).merge(branches ? { branches: branches[_1.id] } : {}) } })
    end

    def sessions
      input  = ProviderApp::WeeklyTimesInputValidator.call!(params, schedule_by: current_provider.schedule_by)
      result = ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: current_provider, user: current_gym_user, input: input)
      render_success(ProviderApp::WeeklyTimesResponseDto.new(result).as_json)
    end

    private

    # [one copy per academy-wide time, { copy id => open branches with the time }], one query (the open branches).
    def academy_wide(rules)
      open = current_provider.branches.active.order(:id).pluck(:id)
      picked = rules.select(&:timetable_id).group_by(&:timetable_id).filter_map do |_, copies|
        here = copies.select { open.include?(_1.branch_id) }
        [ open.lazy.filter_map { |id| here.find { _1.branch_id == id } }.first, here.size ] if here.any?
      end
      [ picked.map(&:first), picked.to_h { |copy, count| [ copy.id, count ] } ]
    end

    # { rule id => places booked in its next session }, one query.
    def next_booked(rules)
      SessionSlot.upcoming.open.where(rule_id: rules.select { _1.kind == "group" }.map(&:id))
                 .select("DISTINCT ON (rule_id) rule_id, booked_count").order(:rule_id, :starts_at)
                 .to_h { [ _1.rule_id, _1.booked_count ] }
    end
  end
end
