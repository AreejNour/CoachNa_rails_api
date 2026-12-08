module ProviderApp
  class MeController < BaseController
    def show
      render_success({
        provider: ProviderJson.call(current_provider),
        user:     GymUserJson.call(current_gym_user)
      })
    end
  end
end
