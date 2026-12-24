module ProviderApp
  # Packages per branch: PATCH /provider/branches/:id/single-prices { groupPiastres?, privatePiastres? } — what a client pays
  # for one session at this branch when the provider's packages are per branch. Same permission as packages.
  class BranchSinglePricesController < BaseController
    # JSON wrapping would nest the body under "branch_single_price"; the keys are read from the top level.
    wrap_parameters false

    def update
      raise ApiError.new(403, "single sessions not available") unless %w[trainer academy].include?(current_provider.kind)

      authorize!("packages.manage")
      input = BranchSinglePricesInputValidator.call!(params)
      SaveBranchSinglePricesOrchestrator.call(provider_id: current_provider.id, input: input)
      render_success({ branch: BranchJson.call(current_provider.branches.find(input.branch_id)) })
    end
  end
end
