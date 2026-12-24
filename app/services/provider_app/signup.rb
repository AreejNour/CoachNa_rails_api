module ProviderApp
  # A provider signs up in two calls: ask for a code, then send it back with their details.
  module Signup
    # The kind is only known at the end, so until then one kind being open is enough.
    def self.request_otp(phone:, country:, lang: nil)
      AppFeature.require_any!(*AppFeature::KIND_KEYS.values)
      e164 = CoachApp::Input.phone(phone, country)
      refuse_registered(e164)

      # Queued for the worker with the code row, in one transaction; answers at once (CodeQueue).
      otp = CodeQueue.issue!(Otp, e164, lang)
      { expiresInSeconds: otp[:expires_in_seconds], devCode: (otp[:code] unless Rails.env.production?) }.compact
    end

    def self.check_code(phone:, country:, code:)
      AppFeature.require_any!(*AppFeature::KIND_KEYS.values)
      code = normalized_code(code)
      e164 = CoachApp::Input.phone(phone, country)
      refuse_registered(e164)

      Otp.check_code(e164, code)
      {}
    end

    # A missing or blank kind signs up a private coach ("trainer"), the only kind the app offers today.
    def self.verify(phone:, country:, code:, password:, name:, email: nil, kind: nil, owner_name: nil, language: nil)
      code     = normalized_code(code)
      password = CoachApp::Password.digest(CoachApp::Input.password(password))
      name     = CoachApp::Input.full_name(name)
      email    = email.nil? ? nil : CoachApp::Input.email(email)
      e164     = CoachApp::Input.phone(phone, country)
      kind     = kind.presence || "trainer"
      CoachApp::Input.invalid! unless Provider::KINDS.include?(kind)
      AppFeature.require_any!(AppFeature.for_kind(kind))
      # An academy's owner is a person, distinct from the academy's name. Trainers ignore it.
      owner_name = kind == "academy" ? CoachApp::Input.full_name(owner_name) : name
      refuse_registered(e164)

      provider = gym_user = nil
      Otp.verify_and_consume(e164, code) do
        ActiveRecord::Base.transaction do
          provider = Provider.create!(name: name, kind: kind, status: "incomplete")
          provider.fill_link_slug!
          Branch.create!(provider: provider, name: name, status: "active")
          gym_user = GymUser.create!(
            provider: provider,
            name: owner_name,
            phone: e164,
            email: email,
            password_hash: password,
            phone_verified_at: Time.current,
            is_owner: true,
            status: "active",
            language: AccountLanguage.for_kind(kind, language)
          )
          CoachBranches.assign_only!(provider)
          Role.seed_system!(provider)
        end
      end

      {
        provider: ProviderJson.call(provider),
        user: GymUserJson.call(gym_user),
        accessToken: AccessToken.sign(gym_user.id),
        refreshToken: RefreshTokens.issue(gym_user.id)
      }
    rescue ActiveRecord::RecordNotUnique => error
      raise ApiError.new(409, error.message.include?("email") ? "email already registered" : "phone already registered")
    end

    def self.normalized_code(code)
      CoachApp::PhoneNumber.ascii_digits(CoachApp::Input.text(code)).strip
    end
    private_class_method :normalized_code

    # One phone = one type: refuse if already registered as a GymUser OR as a Coach.
    def self.refuse_registered(e164)
      if GymUser.current.exists?(phone: e164) || Coach.exists?(phone: e164)
        raise ApiError.new(409, "phone already registered")
      end
    end
    private_class_method :refuse_registered
  end
end
