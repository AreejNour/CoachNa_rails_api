module ProviderApp
  class SessionsController < ApplicationController
    include LoginRateLimit

    def login
      e164     = CoachApp::Input.phone(params[:phone], params[:country])
      password = CoachApp::Input.text(params[:password])
      gym_user = GymUser.current.find_by(phone: e164)
      unless gym_user&.can_sign_in? && CoachApp::Password.verify(password, gym_user.password_hash)
        raise ApiError.new(401, "invalid credentials")
      end
      raise ApiError.new(403, "academy not available") if gym_user.academy_blocked?

      render_success({
        provider:     ProviderJson.for_member(gym_user.provider, gym_user),
        user:         GymUserJson.call(gym_user),
        accessToken:  AccessToken.sign(gym_user.id),
        refreshToken: RefreshTokens.issue(gym_user.id)
      })
    end

    def refresh
      presented = CoachApp::Input.text(params[:refreshToken])
      tokens = ProviderRefreshToken.transaction do
        gym_user_id = RefreshTokens.rotate(presented) || raise(ApiError.new(401, "invalid refresh token"))
        user = GymUser.find_by(id: gym_user_id)
        raise ApiError.new(401, "invalid refresh token") unless user&.can_sign_in? && !user.academy_blocked?
        { accessToken: AccessToken.sign(gym_user_id), refreshToken: RefreshTokens.issue(gym_user_id) }
      end
      render_success(tokens)
    end

    def logout
      RefreshTokens.revoke(CoachApp::Input.text(params[:refreshToken]))
      render_success({})
    end
  end
end
