module CoachApp
  class MeController < BaseController
    def show
      render_success({ coach: CoachJson.call(current_coach) })
    end

    # Allowed in every status: the email is for notifications and a forgotten password, not part of
    # the reviewed profile.
    def update_email
      EmailChange.call!(current_coach, email: params[:email], current_password: params[:currentPassword])
      render_success({ coach: CoachJson.call(current_coach) })
    end

    # Signs the coach out everywhere else; send `refreshToken` to keep this device's session.
    def update_password
      PasswordChange.call!(current_coach, current_password: params[:currentPassword],
                                          new_password: params[:newPassword],
                                          keep_refresh_token: params[:refreshToken])
      head :no_content
    end
  end
end
