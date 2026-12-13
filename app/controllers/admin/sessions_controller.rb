module Admin
  class SessionsController < BaseController
    skip_before_action :require_admin, only: %i[new create]

    # 10 sign-in attempts per 15 minutes, counted separately per IP and per email.
    rate_limit to: 10, within: 15.minutes, only: :create, store: LoginRateLimit::STORE, scope: "admin-login", name: "ip",
               by: -> { request.remote_ip }, with: -> { too_many_attempts }
    rate_limit to: 10, within: 15.minutes, only: :create, store: LoginRateLimit::STORE, scope: "admin-login", name: "email",
               by: -> { submitted_email }, with: -> { too_many_attempts }

    def new; end

    def create
      admin = AdminUser.find_by(email: submitted_email)
      if admin&.authenticate(clean(params[:password]))
        reset_session
        session[:admin_id] = admin.id
        redirect_to admin_root_path
      else
        flash.now[:alert] = "Wrong email or password."
        render :new
      end
    end

    def destroy
      reset_session
      redirect_to admin_login_path
    end

    private

    def submitted_email
      clean(params[:email]).downcase.strip
    end

    # Broken encoding and null bytes would crash the lookup; they can't be part of a real value.
    def clean(value)
      value.to_s.scrub("").delete("\0")
    end

    def too_many_attempts
      flash.now[:alert] = "Too many sign-in attempts. Try again in 15 minutes."
      render :new, status: :too_many_requests
    end
  end
end
