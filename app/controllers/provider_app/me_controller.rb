module ProviderApp
  class MeController < BaseController
    # Typing the password to delete the account: the same budget as signing in, counted per account and per IP.
    rate_limit to: 10, within: 15.minutes, only: :destroy, store: LoginRateLimit::STORE, scope: "delete-account", name: "account",
               by: -> { current_gym_user&.id || request.remote_ip }, with: -> { render_failure(:too_many_requests, "too many attempts") }
    rate_limit to: 10, within: 15.minutes, only: :destroy, store: LoginRateLimit::STORE, scope: "delete-account", name: "ip",
               by: -> { request.remote_ip }, with: -> { render_failure(:too_many_requests, "too many attempts") }
    def show
      render_success(me_json)
    end

    # Owners and academy coaches, in every account status: the email is for notifications and a
    # forgotten password.
    def update_email
      CoachApp::EmailChange.call!(current_gym_user, email: params[:email], current_password: params[:currentPassword])
      render_success(me_json)
    end

    # The app language, for messages sent to this account. Gym staff are frozen: it answers but saves nothing.
    def update_language
      render_success({ language: AccountLanguage.save!(current_gym_user, params[:language]) })
    end

    # Signs the member out everywhere else; send `refreshToken` to keep this device's session.
    def update_password
      CoachApp::PasswordChange.call!(current_gym_user, current_password: params[:currentPassword],
                                                       new_password: params[:newPassword],
                                                       keep_refresh_token: params[:refreshToken])
      head :no_content
    end

    # Deletes the signed-in account (and, for an owner, the whole academy). Every phone is signed out.
    def destroy
      input = DeleteAccountInputValidator.call!(params)
      result = DeleteAccountOrchestrator.call(user: current_gym_user, input: input)
      render_success(DeleteAccountResponseDto.new(result).as_json)
    end

    # What deleting would do: the day the account goes while clients still have what they paid for (see DeletionDateService).
    # A gym can't delete from the app.
    def deletion
      account = (loaded = DeleteAccountContext.load(user_id: current_gym_user.id, now: Time.current)) && DeleteAccountDto.new(loaded)
      return render_failure(:forbidden, "forbidden") if account.nil? || account.gym?

      render_success(DeletionPreviewDto.new(account, DeletionDateService.new(account).call).as_json)
    end

    # "Keep my account": takes back a deletion that waits for clients. An owner or private coach only.
    def keep
      return render_failure(:not_found, "not requested") unless DeletionRequestWriter.keep!(provider_id: current_provider.id, now: Time.current)

      render_success({ kept: true })
    end

    private

    def me_json
      { provider: ProviderJson.for_member(current_provider, current_gym_user), user: GymUserJson.call(current_gym_user) }
    end
  end
end
