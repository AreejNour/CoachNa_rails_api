# Not signed in: a forgotten password for the unified coach app sign-in (see PasswordReset).
class PasswordResetsController < ApplicationController
  # 20 requests or confirmations per 15 minutes per IP, one budget for both. The wrong-code limit
  # is the code's own (PhoneOtp).
  rate_limit to: 20, within: 15.minutes, store: LoginRateLimit::STORE, scope: "password-reset", name: "ip",
             by: -> { request.remote_ip }, with: -> { render_failure(:too_many_requests, "too many attempts") }

  def request_code
    render_success(PasswordReset.request_code(phone: params[:phone], country: params[:country], email: params[:email],
                                              lang: params[:lang]))
  end

  def confirm
    render_success(PasswordReset.confirm(phone: params[:phone], country: params[:country], email: params[:email],
                                         code: params[:code], new_password: params[:newPassword],
                                         language: params[:language]))
  end
end
