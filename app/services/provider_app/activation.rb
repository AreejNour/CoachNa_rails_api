module ProviderApp
  # An academy coach the owner added (status "invited", no password) claims their account: a code
  # to their phone, then the code + a new password makes them active and signs them in. Separate
  # from Signup, which refuses phones that already exist. Ported from CoachNa_training_api.
  module Activation
    def self.request_otp(phone:, country:, lang: nil)
      e164 = CoachApp::Input.phone(phone, country)
      find_invited!(e164)

      # Queued for the worker with the code row, in one transaction; answers at once (CodeQueue).
      otp = CodeQueue.issue!(Otp, e164, lang)
      { expiresInSeconds: otp[:expires_in_seconds], devCode: (otp[:code] unless Rails.env.production?) }.compact
    end

    def self.activate(phone:, country:, code:, password:, language: nil)
      normalized = CoachApp::PhoneNumber.ascii_digits(CoachApp::Input.text(code)).strip
      password   = CoachApp::Password.digest(CoachApp::Input.password(password))
      e164       = CoachApp::Input.phone(phone, country)
      find_invited!(e164)

      user = nil
      Otp.verify_and_consume(e164, normalized) do
        user = find_invited!(e164)
        user.update!(password_hash: password, phone_verified_at: Time.current, status: "active")
        tell_owner!(user)
        AccountLanguage.save_on_sign_in(user, language)
      end

      {
        provider:     ProviderJson.for_member(user.provider, user),
        user:         GymUserJson.call(user),
        accessToken:  AccessToken.sign(user.id),
        refreshToken: RefreshTokens.issue(user.id)
      }
    end

    def self.find_invited!(e164)
      user = GymUser.find_by(phone: e164, status: "invited") || raise(ApiError.new(404, "no pending invite"))
      raise ApiError.new(403, "academy not available") if user.academy_blocked?
      # Invited, then the owner switched their app access off (A2).
      raise ApiError.new(403, "no app access") unless user.app_access?

      user
    end

    def self.tell_owner!(coach)
      owner = coach.provider.gym_users.find_by(is_owner: true)
      return if owner.nil? || owner.id == coach.id

      # The words are in Node's src/notify/catalog/places.ts (academy_coach.joined); the coach's name is read when it is sent.
      Notify.call!(type: "academy_coach.joined", channels: %w[in_app push], to: { type: "provider", id: owner.id }, refs: { gymUserId: coach.id })
    end
    private_class_method :find_invited!, :tell_owner!
  end
end
