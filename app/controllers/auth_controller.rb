class AuthController < ApplicationController
  include LoginRateLimit

  def login
    e164     = CoachApp::Input.phone(params[:phone], params[:country])
    password = CoachApp::Input.text(params[:password])

    coach = Coach.find_by(phone: e164)
    return render_success(UnifiedSignIn.for_coach(coach)) if coach && CoachApp::Password.verify(password, coach.password_hash)

    gym_user = GymUser.current.find_by(phone: e164)
    if gym_user&.can_sign_in? && CoachApp::Password.verify(password, gym_user.password_hash)
      data = UnifiedSignIn.for_gym_user(gym_user)
      AccountLanguage.save_on_sign_in(gym_user, params[:language])
      return render_success(data)
    end

    raise ApiError.new(401, "invalid credentials")
  end
end
