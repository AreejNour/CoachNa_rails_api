module ProviderApp
  # A private coach's own details, shown to clients: man or woman, years of experience, languages. An
  # academy owner sets them for each coach on the coaches list instead (CoachesController).
  class CoachDetailsController < BaseController
    def update
      raise ApiError.new(403, "forbidden") unless current_provider.kind == "trainer" && current_gym_user.is_owner
      raise ApiError.new(409, "details not editable") unless Provider::COACHES_EDITABLE_STATUSES.include?(current_provider.status)

      attrs = CoachDetails.attributes(CoachDetails.given(params))
      CoachApp::Input.invalid! if attrs.empty?

      current_gym_user.update!(attrs)
      render_success({ user: GymUserJson.call(current_gym_user) })
    end
  end
end
