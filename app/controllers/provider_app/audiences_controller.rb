module ProviderApp
  # The session types the provider offers (audiences: one or more of mixed / women / men / kids; older apps
  # send one `audience`, mixed = all of them), the people-of-determination tag and the ages of
  # the children they take (childAges: { min, max }, or null to clear). Editable while incomplete or approved.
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
      has_ages = params.key?(:childAges)
      CoachApp::Input.invalid! unless has_audience || has_tag || has_ages
      tag = params[:peopleOfDetermination]
      CoachApp::Input.invalid! if has_tag && !(tag == true || tag == false)
      audiences = requested_audiences if has_audience

      ages = child_ages(params[:childAges]) if has_ages

      Provider.transaction do
        ProviderApp::ProviderAudience.set!(current_provider, audiences) if has_audience
        current_provider.update!(people_of_determination: tag) if has_tag
        current_provider.update!(child_min_age: ages&.first, child_max_age: ages&.last) if has_ages
      end
      render_success({ provider: ProviderJson.call(current_provider.reload) })
    end

    private

    def requested_audiences
      return ProviderApp::ProviderAudience.parse(params[:audience].to_s) unless params.key?(:audiences)

      CoachApp::Input.invalid! unless params[:audiences].is_a?(Array)
      ProviderApp::ProviderAudience.parse(params[:audiences])
    end

    # [min, max], or nil to clear.
    def child_ages(raw)
      return nil if raw.nil?

      CoachApp::Input.invalid! unless raw.is_a?(ActionController::Parameters)
      ages = [ raw[:min], raw[:max] ]
      CoachApp::Input.invalid! unless ages.all? { _1.is_a?(Integer) && Provider::CHILD_AGES.cover?(_1) } && ages[0] <= ages[1]
      ages
    end
  end
end
