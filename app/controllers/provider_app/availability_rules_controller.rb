module ProviderApp
  # The coach's weekly times: the list, and saving them (the private week and groups of one coach at one branch, together).
  class AvailabilityRulesController < BaseController
    def index
      rules = own_rows(current_provider.availability_rules).includes(:sport).order(:created_at).to_a
      booked = next_booked(rules)
      render_success({ rules: rules.map { ProviderApp::AvailabilityRuleJson.call(_1, next_booked: booked[_1.id]) } })
    end

    def sessions
      input  = ProviderApp::WeeklyTimesInputValidator.call!(params)
      result = ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: current_provider, user: current_gym_user, input: input)
      render_success(ProviderApp::WeeklyTimesResponseDto.new(result).as_json)
    end

    private

    # { rule id => places booked in its next session }, one query.
    def next_booked(rules)
      SessionSlot.upcoming.open.where(rule_id: rules.select { _1.kind == "group" }.map(&:id))
                 .select("DISTINCT ON (rule_id) rule_id, booked_count").order(:rule_id, :starts_at)
                 .to_h { [ _1.rule_id, _1.booked_count ] }
    end
  end
end
