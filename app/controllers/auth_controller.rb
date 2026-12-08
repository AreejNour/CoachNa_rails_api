class AuthController < ApplicationController
  def login
    e164     = CoachApp::Input.phone(params[:phone], params[:country])
    password = CoachApp::Input.text(params[:password])

    coach = Coach.find_by(phone: e164)
    if coach && CoachApp::Password.verify(password, coach.password_hash)
      return render_success({
        type:         "coach",
        coach:        CoachApp::CoachJson.call(coach),
        accessToken:  CoachApp::AccessToken.sign(coach.id),
        refreshToken: CoachApp::RefreshTokens.issue(coach.id)
      })
    end

    gym_user = GymUser.find_by(phone: e164)
    if gym_user && gym_user.password_hash.present? && CoachApp::Password.verify(password, gym_user.password_hash)
      return render_success({
        type:         "provider",
        provider:     ProviderApp::ProviderJson.call(gym_user.provider),
        user:         ProviderApp::GymUserJson.call(gym_user),
        accessToken:  ProviderApp::AccessToken.sign(gym_user.id),
        refreshToken: ProviderApp::RefreshTokens.issue(gym_user.id)
      })
    end

    raise ApiError.new(401, "invalid credentials")
  end
end
