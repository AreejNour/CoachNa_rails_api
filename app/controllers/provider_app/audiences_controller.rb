module ProviderApp
  # The session types the provider offers (audiences: one or more of mixed / women / men / kids; older apps
  # send one `audience`, mixed = all of them) and the people-of-determination tag. Editable while incomplete or approved.
  # The children's ages are the age rules now (B: AgeRulesController).
  class AudiencesController < BaseController
    # JSON wrapping would nest the body under "audience" (the controller name) and clash with that key.
    wrap_parameters false

    def update
      raise ApiError.new(403, "audience not available") unless %w[trainer academy].include?(current_provider.kind)

      unless Provider::SPORTS_EDITABLE_STATUSES.include?(current_provider.status)
        raise ApiError.new(409, "audience not editable")
      end

      authorize!("branch.edit", branch: current_provider.branch)

      has_audience = params.key?(:audiences) || params.key?(:audience)
      has_tag = params.key?(:peopleOfDetermination)
      CoachApp::Input.invalid! unless has_audience || has_tag
      tag = params[:peopleOfDetermination]
      CoachApp::Input.invalid! if has_tag && !(tag == true || tag == false)
      audiences = requested_audiences if has_audience

      Provider.transaction do
        ProviderApp::ProviderAudience.set!(current_provider, audiences) if has_audience
        current_provider.update!(people_of_determination: tag) if has_tag
      end
      render_success({ provider: ProviderJson.call(current_provider.reload) })
    end

    private

    def requested_audiences
      return ProviderApp::ProviderAudience.parse(params[:audience].to_s) unless params.key?(:audiences)

      CoachApp::Input.invalid! unless params[:audiences].is_a?(Array)
      ProviderApp::ProviderAudience.parse(params[:audiences])
    end
  end
end
