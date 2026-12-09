module ProviderApp
  # Who the provider is for (mixed / women / men / kids). Editable while incomplete or approved.
  class AudiencesController < BaseController
    def update
      unless Provider::SPORTS_EDITABLE_STATUSES.include?(current_provider.status)
        raise ApiError.new(409, "audience not editable")
      end

      authorize!("branch.edit", branch: current_provider.branch)
      ProviderApp::ProviderAudience.set!(current_provider, params[:audience].to_s)
      render_success({ provider: ProviderJson.call(current_provider.reload) })
    end
  end
end
