module ProviderApp
  class MeController < BaseController
    def show
      render_success(me_json)
    end

    # Owners and academy coaches, in every account status: the email is for notifications.
    def update_email
      email = CoachApp::Input.email(params[:email])
      raise ApiError.new(409, "email already registered") if GymUser.email_taken?(email, except_id: current_gym_user.id)

      current_gym_user.update!(email: email)
      render_success(me_json)
    rescue ActiveRecord::RecordNotUnique
      raise ApiError.new(409, "email already registered")
    end

    # Signs the member out everywhere else; send `refreshToken` to keep this device's session.
    def update_password
      CoachApp::PasswordChange.call!(current_gym_user, current_password: params[:currentPassword],
                                                       new_password: params[:newPassword],
                                                       keep_refresh_token: params[:refreshToken])
      head :no_content
    end

    private

    def me_json
      { provider: ProviderJson.for_member(current_provider, current_gym_user), user: GymUserJson.call(current_gym_user) }
    end
  end
end
