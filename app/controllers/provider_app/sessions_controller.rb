module ProviderApp
  class SessionsController < ApplicationController
    def login
      e164     = CoachApp::Input.phone(params[:phone], params[:country])
      password = CoachApp::Input.text(params[:password])
      gym_user = GymUser.current.find_by(phone: e164)
      unless gym_user&.can_sign_in? && CoachApp::Password.verify(password, gym_user.password_hash)
        raise ApiError.new(401, "invalid credentials")
      end

      render_success({
        provider:     ProviderJson.call(gym_user.provider),
        user:         GymUserJson.call(gym_user),
        accessToken:  AccessToken.sign(gym_user.id),
        refreshToken: RefreshTokens.issue(gym_user.id)
      })
    end

    def refresh
      presented = CoachApp::Input.text(params[:refreshToken])
      tokens = ProviderRefreshToken.transaction do
        gym_user_id = RefreshTokens.rotate(presented) || raise(ApiError.new(401, "invalid refresh token"))
        raise ApiError.new(401, "invalid refresh token") unless GymUser.find_by(id: gym_user_id)&.can_sign_in?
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
