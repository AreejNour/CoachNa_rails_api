# Forgotten password for the unified coach app sign-in: a code by WhatsApp (to the account's phone) or
# by email (to the account's email), then a new password.
# Nothing here may tell whether a number or an email has an account: a code row is made for every valid
# one (so the cooldown and hourly limits answer the same), and only the message depends on the account.
module PasswordReset
  # Email codes live in the same table, with the address where the phone goes, under their own purpose.
  PHONE_OTP = PhoneOtp.new("coach_app", purpose: "reset_password")
  EMAIL_OTP = PhoneOtp.new("coach_app", purpose: "reset_password_email")

  # Privacy (M5, approved 2026-12-23, option B): every case makes the code row and looks the account up before the
  # answer; queueing or sending the code to an account happens after it, through `after_reply` (the controller runs it
  # once Puma has written the answer), so the answer's time doesn't tell whether an account exists. Without
  # `after_reply` the work runs at once, as before.
  def self.request_code(phone: nil, country: nil, email: nil, lang: nil, after_reply: nil)
    by, value = target(phone, country, email)
    later = after_reply || ->(&work) { work.call }
    otp = by == :phone && CodeQueue.ready? ? queue_code(value, lang, later) : send_code(by, value, lang, later)
    { expiresInSeconds: otp[:expires_in_seconds], devCode: (otp[:code] unless Rails.env.production?) }.compact
  end

  # Returns what /auth/login answers. The new password is checked first so a bad one doesn't use
  # up the code; the code, the new password and the end of every session commit together.
  def self.confirm(code:, new_password:, phone: nil, country: nil, email: nil, language: nil)
    by, value = target(phone, country, email)
    code      = CoachApp::Input.text(code)
    password  = CoachApp::Input.password(new_password)
    digest    = CoachApp::Password.digest(password)

    coach = gym_user = nil
    otp_for(by).verify_and_consume(value, code) do
      coach, gym_user = accounts(by, value, lock: true)
      raise ApiError.new(400, "otp expired") unless coach || gym_user

      if coach
        coach.update!(password_hash: digest)
        CoachApp::RefreshTokens.revoke_all(coach.id)
      end
      if gym_user
        gym_user.update!(password_hash: digest)
        ProviderApp::RefreshTokens.revoke_all(gym_user.id)
        AccountLanguage.save_on_sign_in(gym_user, language)
      end
    end

    [ coach, gym_user ].compact.map(&:phone).uniq.each { LoginRateLimit.clear_phone(_1) }
    coach ? UnifiedSignIn.for_coach(coach) : UnifiedSignIn.for_gym_user(gym_user)
  end

  # What the person typed, checked: [ :email, "a@b.co" ] or [ :phone, "+2010..." ].
  def self.target(phone, country, email)
    email.nil? ? [ :phone, CoachApp::Input.phone(phone, country) ] : [ :email, CoachApp::Input.email(email) ]
  end
  private_class_method :target

  def self.otp_for(by) = by == :email ? EMAIL_OTP : PHONE_OTP
  private_class_method :otp_for

  # The coach and the provider member (an invited, removed or passwordless one can't reset: they
  # activate instead) that use this phone or email.
  def self.accounts(by, value, lock: false)
    match = by == :email ? [ "lower(email) = ?", value ] : { phone: value }
    coaches = lock ? Coach.lock : Coach
    users = lock ? GymUser.current.lock : GymUser.current
    gym_user = users.find_by(match)
    [ coaches.find_by(match), (gym_user if gym_user&.can_sign_in?) ]
  end
  private_class_method :accounts

  # A phone code goes through the `code` queue (CodeQueue): every number gets a code row before the answer; an account's
  # outbox row is written after it (M5), and nobody waits for the send. A number without an account gets nothing queued.
  # The queue row is written after the answer (M5); the request's IP is read now, as Current is reset by then.
  def self.queue_code(phone, lang, later)
    otp = PHONE_OTP.create(phone)
    if accounts(:phone, phone).any?
      ip = Current.end_user_ip
      later.call { enqueue_hidden(otp, lang, ip) }
    end
    otp
  end
  private_class_method :queue_code

  # A failed enqueue is only logged (the answer has gone; a 500 before M5 would have told the number has an account):
  # the code row stays, and the log has the error class only, never the code or the number.
  def self.enqueue_hidden(otp, lang, ip)
    ActiveRecord::Base.transaction do
      CodeQueue.enqueue!(verification_id: otp[:verification_id], code: otp[:code], lang: lang, ip: ip)
    end
  rescue ActiveRecord::ActiveRecordError, CodeSeal::Error => e
    Rails.logger.warn("[password_reset] code not queued: #{e.class}")
  end
  private_class_method :enqueue_hidden

  # An email code, or (TEMPORARY, CodeQueue.ready?) a phone code sent directly when CODE_QUEUE_KEY is missing outside production.
  def self.send_code(by, value, lang, later)
    otp = otp_for(by).create(value)
    later.call { deliver(by, value, otp[:code], lang) } if accounts(by, value).any?
    otp
  end
  private_class_method :send_code

  # A failed send looks like a sent one to the caller; the log has the reason, never the code or address.
  def self.deliver(by, value, code, lang)
    return CoachApp::OtpSender.deliver(value, code, lang) if by == :phone

    CoachApp::Outbox.enqueue_and_publish_after_commit!(
      kind: "email", payload: { to: value, template: "password_reset_code", data: { code: code } }
    )
  rescue ApiError => error
    Rails.logger.warn("[password_reset] code not sent: #{error.message}")
  end
  private_class_method :deliver
end
