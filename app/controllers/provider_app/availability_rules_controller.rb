module ProviderApp
  class AvailabilityRulesController < BaseController
    def index
      rules = own_rows(current_provider.availability_rules).order(:created_at)
      render_success({ rules: rules.map { ProviderApp::AvailabilityRuleJson.call(_1) } })
    end

    def create
      require_schedulable!
      attrs  = ProviderApp::AvailabilityRuleParams.parse(params, provider: current_provider)
      branch = current_provider.branches.find(attrs[:branch_id])
      authorize!("schedule.manage", branch: branch)
      require_assigned!(attrs[:coach_id], attrs[:branch_id])
      rule = current_provider.availability_rules.create!(attrs)
      ProviderApp::SlotGenerator.materialize_rule(rule)
      render_success({ rule: ProviderApp::AvailabilityRuleJson.call(rule) }, status: :created)
    end

    def update
      rule = owned!(params[:id])
      require_schedulable!
      authorize!("schedule.manage", branch: rule.branch)
      attrs = ProviderApp::AvailabilityRuleParams.parse(params, provider: current_provider)
      if attrs[:branch_id] != rule.branch_id || attrs[:coach_id] != rule.coach_id
        require_assigned!(attrs[:coach_id], attrs[:branch_id])
      end
      ProviderApp::SlotGenerator.purge_future_open(rule)
      rule.update!(attrs)
      ProviderApp::SlotGenerator.materialize_rule(rule)
      render_success({ rule: ProviderApp::AvailabilityRuleJson.call(rule) })
    end

    def destroy
      rule = owned!(params[:id])
      require_schedulable!
      authorize!("schedule.manage", branch: rule.branch)
      ProviderApp::SlotGenerator.purge_future_open(rule)
      rule.destroy!
      render_success({})
    end

    def publish
      rule = owned!(params[:id])
      require_schedulable!
      authorize!("schedule.manage", branch: rule.branch)
      value = params[:published]
      CoachApp::Input.invalid! unless value == true || value == false
      rule.update!(published: value)
      ProviderApp::SlotGenerator.purge_future_open(rule)
      ProviderApp::SlotGenerator.materialize_rule(rule)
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
