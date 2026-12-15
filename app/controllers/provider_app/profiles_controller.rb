module ProviderApp
  class ProfilesController < BaseController
    def update
      authorize!("branch.edit", branch: current_provider.branch)

      # Parse and strip working_hours — not applicable to trainers in M2.
      attrs = ProfileParams.parse(params, kind: current_provider.kind)
      attrs.delete(:working_hours)
      raise ApiError.new(409, "profile not editable") unless editable?(attrs.keys)

      current_provider.branch.update!(attrs)
      render_success({ provider: ProviderJson.call(current_provider.reload) })
    end

    private

    # Once approved, a private coach or academy may still change the description (no re-review), nothing else here.
    def editable?(keys)
      return true if Provider::EDITABLE_STATUSES.include?(current_provider.status)

      current_provider.status == "approved" && current_provider.kind != "gym" && keys == [ :description ]
    end
  end
end
