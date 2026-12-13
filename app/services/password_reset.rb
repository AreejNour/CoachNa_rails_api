# Forgotten password for the unified coach app sign-in: a WhatsApp code, then a new password.
# Nothing here may tell whether a number has an account: a code row is made for every valid
# number (so the cooldown and hourly limits answer the same), and only the WhatsApp message
# depends on the account.
module PasswordReset
  OTP = PhoneOtp.new("coach_app", purpose: "reset_password")

  def self.request_code(phone:, country:, lang: nil)
    e164 = CoachApp::Input.phone(phone, country)
    otp = OTP.create(e164)
    deliver(e164, otp[:code], lang) if eligible?(e164)
    { expiresInSeconds: otp[:expires_in_seconds], devCode: (otp[:code] unless Rails.env.production?) }.compact
  end

  # Returns what /auth/login answers. The new password is checked first so a bad one doesn't use
  # up the code; the code, the new password and the end of every session commit together.
  def self.confirm(phone:, country:, code:, new_password:)
    e164     = CoachApp::Input.phone(phone, country)
    code     = CoachApp::Input.text(code)
    password = CoachApp::Input.password(new_password)
    digest   = CoachApp::Password.digest(password)

    coach = gym_user = nil
    OTP.verify_and_consume(e164, code) do
      coach, gym_user = accounts(e164, lock: true)
      raise ApiError.new(400, "otp expired") unless coach || gym_user

      if coach
        coach.update!(password_hash: digest)
        CoachApp::RefreshTokens.revoke_all(coach.id)
      end
      if gym_user
        gym_user.update!(password_hash: digest)
        ProviderApp::RefreshTokens.revoke_all(gym_user.id)
      end
    end

    LoginRateLimit.clear_phone(e164)
    coach ? UnifiedSignIn.for_coach(coach) : UnifiedSignIn.for_gym_user(gym_user)
  end

  def self.eligible?(e164) = accounts(e164).any?

  # The coach and the provider member (an invited, removed or passwordless one can't reset: they
  # activate instead) that use this phone.
  def self.accounts(e164, lock: false)
    coaches = lock ? Coach.lock : Coach
    users = lock ? GymUser.current.lock : GymUser.current
    gym_user = users.find_by(phone: e164)
    [ coaches.find_by(phone: e164), (gym_user if gym_user&.can_sign_in?) ]
  end
  private_class_method :accounts

  # A failed send looks like a sent one to the caller; the log has the reason, never the code or number.
  def self.deliver(e164, code, lang)
    CoachApp::OtpSender.deliver(e164, code, lang)
  rescue ApiError => error
    Rails.logger.warn("[password_reset] code not sent: #{error.message}")
  end
  private_class_method :deliver
end
