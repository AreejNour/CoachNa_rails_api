module ProviderApp
  # An academy coach the owner added (status "invited", no password) claims their account: a code
  # to their phone, then the code + a new password makes them active and signs them in. Separate
  # from Signup, which refuses phones that already exist. Ported from CoachNa_training_api.
  module Activation
    def self.request_otp(phone:, country:, lang: nil)
      e164 = CoachApp::Input.phone(phone, country)
      find_invited!(e164)

      otp = Otp.create(e164)
      CoachApp::OtpSender.deliver(e164, otp[:code], lang)
      { expiresInSeconds: otp[:expires_in_seconds], devCode: (otp[:code] unless Rails.env.production?) }.compact
    end

    def self.activate(phone:, country:, code:, password:)
      normalized = CoachApp::PhoneNumber.ascii_digits(CoachApp::Input.text(code)).strip
      password   = CoachApp::Password.digest(CoachApp::Input.password(password))
      e164       = CoachApp::Input.phone(phone, country)
      find_invited!(e164)

      user = nil
      Otp.verify_and_consume(e164, normalized) do
        user = find_invited!(e164)
        user.update!(password_hash: password, phone_verified_at: Time.current, status: "active")
        tell_owner!(user)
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

      user
    end

    def self.tell_owner!(coach)
      owner = coach.provider.gym_users.find_by(is_owner: true)
      return if owner.nil? || owner.id == coach.id

      CoachApp::Outbox.push!(
        payload: { recipient: { type: "provider", id: owner.id },
                   title: { ar: "انضم #{coach.name} إلى فريقك", en: "#{coach.name} joined your team" },
                   body: { ar: "يمكنه الآن رؤية حصصه ومراسلة عملائه.", en: "They can now see their sessions and message their clients." },
                   data: { screen: "provider_coaches", coachId: coach.id } },
        type: "coach_joined"
      )
    end
    private_class_method :find_invited!, :tell_owner!
  end
end
