module ProviderApp
  # The sports a private coach or academy teaches. Editable while incomplete or approved (no re-review).
  class SportsController < BaseController
    def update
      unless Provider::SPORTS_EDITABLE_STATUSES.include?(current_provider.status)
        raise ApiError.new(409, "sports not editable")
      end

      authorize!("branch.edit", branch: current_provider.branch)
      sports = Sports.parse(params[:sports], kind: current_provider.kind)
      current_provider.update!(sports: sports)
      render_success({ provider: ProviderJson.call(current_provider.reload) })
    end
  end
end
