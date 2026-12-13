module ProviderApp
  class MeController < BaseController
    def show
      render_success(me_json)
    end

    # Owners and academy coaches, in every account status: the email is for notifications and a
    # forgotten password.
    def update_email
      CoachApp::EmailChange.call!(current_gym_user, email: params[:email], current_password: params[:currentPassword])
      render_success(me_json)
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
