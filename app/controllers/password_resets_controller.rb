# Not signed in: a forgotten password for the unified coach app sign-in (see PasswordReset).
class PasswordResetsController < ApplicationController
  # 20 requests or confirmations per 15 minutes per IP, one budget for both. The wrong-code limit
  # is the code's own (PhoneOtp).
  rate_limit to: 20, within: 15.minutes, store: LoginRateLimit::STORE, scope: "password-reset", name: "ip",
             by: -> { request.remote_ip }, with: -> { render_failure(:too_many_requests, "too many attempts") }

  def request_code
    render_success(PasswordReset.request_code(phone: params[:phone], country: params[:country], email: params[:email],
                                              lang: params[:lang], after_reply: method(:after_reply)))
  end

  def confirm
    render_success(PasswordReset.confirm(phone: params[:phone], country: params[:country], email: params[:email],
                                         code: params[:code], new_password: params[:newPassword],
                                         language: params[:language]))
  end

  private

  # Runs `work` once Puma has written the answer (M5: its time must not tell whether an account exists), with its own
  # executor (database connection) and the request's Current values. Inline where there is no Puma hook (tests). A
  # failure is only logged, by class: the answer has gone, and the error could carry the number.
  def after_reply(&work)
    hooks = request.env["rack.after_reply"]
    return work.call unless hooks

    current = Current.attributes
    hooks << lambda do
      Rails.application.executor.wrap { Current.set(current) { work.call } }
    rescue StandardError => e
      Rails.logger.warn("[password_reset] after-reply work failed: #{e.class}")
    end
  end
end
