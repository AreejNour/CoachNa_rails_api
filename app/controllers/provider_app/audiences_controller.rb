module ProviderApp
  # Who the provider is for (mixed / women / men / kids) and the people-of-determination tag. Editable while incomplete or approved.
  class AudiencesController < BaseController
    # JSON wrapping would nest the body under "audience" (the controller name) and clash with that key.
    wrap_parameters false

    def update
      raise ApiError.new(403, "audience not available") unless %w[trainer academy].include?(current_provider.kind)

      unless Provider::SPORTS_EDITABLE_STATUSES.include?(current_provider.status)
        raise ApiError.new(409, "audience not editable")
      end

      authorize!("branch.edit", branch: current_provider.branch)

      has_audience = params.key?(:audience)
      has_tag = params.key?(:peopleOfDetermination)
      CoachApp::Input.invalid! unless has_audience || has_tag
      tag = params[:peopleOfDetermination]
      CoachApp::Input.invalid! if has_tag && !(tag == true || tag == false)
      audience = params[:audience].to_s
      CoachApp::Input.invalid! if has_audience && !Provider::AUDIENCES.include?(audience)

      Provider.transaction do
        ProviderApp::ProviderAudience.set!(current_provider, audience) if has_audience
        current_provider.update!(people_of_determination: tag) if has_tag
      end
      render_success({ provider: ProviderJson.call(current_provider.reload) })
    end
  end
end
