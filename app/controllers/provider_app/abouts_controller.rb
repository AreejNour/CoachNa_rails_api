module ProviderApp
  # An academy's own description, which clients read first (its branches each have their own). The owner may
  # change it while incomplete or approved, with no re-review. A blank one clears it.
  class AboutsController < BaseController
    # JSON wrapping would nest the body under "about" (the controller name) and clash with that key.
    wrap_parameters false

    def update
      raise ApiError.new(403, "forbidden") unless current_provider.kind == "academy" && current_gym_user.is_owner

      unless Provider::SCHEDULABLE_STATUSES.include?(current_provider.status)
        raise ApiError.new(409, "about not editable")
      end

      CoachApp::Input.invalid! unless params.key?(:about)
      current_provider.update!(about: ProfileFieldParams.description(params[:about]))
      render_success({ provider: ProviderJson.call(current_provider) })
    end
  end
end
