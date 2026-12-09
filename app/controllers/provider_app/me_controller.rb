module ProviderApp
  class MeController < BaseController
    def show
      render_success({
        provider: ProviderJson.for_member(current_provider, current_gym_user),
        user:     GymUserJson.call(current_gym_user)
      })
    end
  end
end
