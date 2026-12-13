module ProviderApp
  class ProfilesController < BaseController
    def update
      unless Provider::EDITABLE_STATUSES.include?(current_provider.status)
        raise ApiError.new(409, "profile not editable")
      end

      authorize!("branch.edit", branch: current_provider.branch)

      # Parse and strip working_hours — not applicable to trainers in M2.
      attrs = ProfileParams.parse(params, kind: current_provider.kind)
      attrs.delete(:working_hours)

      current_provider.branch.update!(attrs)
      render_success({ provider: ProviderJson.call(current_provider.reload) })
    end
  end
end
