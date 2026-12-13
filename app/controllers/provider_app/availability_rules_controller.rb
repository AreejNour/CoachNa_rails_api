module ProviderApp
  class AvailabilityRulesController < BaseController
    def index
      rules = own_rows(current_provider.availability_rules).order(:created_at)
      render_success({ rules: rules.map { ProviderApp::AvailabilityRuleJson.call(_1) } })
    end

    def create
      require_schedulable!
      attrs  = ProviderApp::AvailabilityRuleParams.parse(params, provider: current_provider)
      branch = current_provider.branches.find_by(id: attrs[:branch_id]) || raise(ApiError.new(404, "branch not found"))
      authorize!("schedule.manage", branch: branch)
      rule = ProviderApp::ScheduleRules.create!(current_provider, attrs)
      render_success({ rule: ProviderApp::AvailabilityRuleJson.call(rule) }, status: :created)
    end

    # Saves one coach's working-hours week at one branch atomically (see ProviderApp::WeekSave).
    def week
      require_schedulable!
      attrs  = ProviderApp::WeekPlan.parse(params, provider: current_provider)
      branch = attrs[:branch]
      authorize!("schedule.manage", branch: branch)
      authorize!("branch.edit", branch: branch) if branch.session_minutes != attrs[:session_minutes]
      require_assigned!(attrs[:coach_id], branch.id)
      result = ProviderApp::WeekSave.call(provider: current_provider, attrs: attrs)
      render_success({ rules: result[:rules].map { ProviderApp::AvailabilityRuleJson.call(_1) }, keptBooked: result[:kept_booked] })
    end

    def update
      rule = owned!(params[:id])
      require_schedulable!
      authorize!("schedule.manage", branch: rule.branch)
      attrs = ProviderApp::AvailabilityRuleParams.parse(params, provider: current_provider)
      ProviderApp::ScheduleRules.update!(current_provider, rule, attrs)
      render_success({ rule: ProviderApp::AvailabilityRuleJson.call(rule) })
    end

    def destroy
      rule = owned!(params[:id])
      require_schedulable!
      authorize!("schedule.manage", branch: rule.branch)
      ProviderApp::ScheduleRules.destroy!(current_provider, rule)
      render_success({})
    end

    def publish
      rule = owned!(params[:id])
      require_schedulable!
      authorize!("schedule.manage", branch: rule.branch)
      ProviderApp::ScheduleRules.set_published!(current_provider, rule, params[:published])
      render_success({ rule: ProviderApp::AvailabilityRuleJson.call(rule) })
    end

    private

    def require_schedulable!
      return if Provider::SCHEDULABLE_STATUSES.include?(current_provider.status)

      raise ApiError.new(409, "schedule not editable in current state")
    end

    def owned!(id)
      current_provider.availability_rules.find_by(id: id) || raise(ApiError.new(404, "not found"))
    end
  end
end
