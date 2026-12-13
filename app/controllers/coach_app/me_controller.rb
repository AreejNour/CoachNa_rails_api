module CoachApp
  class MeController < BaseController
    def show
      render_success({ coach: CoachJson.call(current_coach) })
    end

    # Allowed in every status: the email is for notifications, not part of the reviewed profile.
    def update_email
      email = Input.email(params[:email])
      raise ApiError.new(409, "email already registered") if Coach.email_taken?(email, except_id: current_coach.id)

      current_coach.update!(email: email)
      render_success({ coach: CoachJson.call(current_coach) })
    rescue ActiveRecord::RecordNotUnique
      raise ApiError.new(409, "email already registered")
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
