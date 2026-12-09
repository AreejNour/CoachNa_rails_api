module Admin
  # Fixes a typo in an admin-created owner's name or phone, only while the owner is still invited
  # (has not activated in the coach app yet). Same one-phone-one-type rule as creation.
  module ProviderOwnerUpdate
    class Invalid < StandardError; end

    ACTIVATED = "The owner has already activated; their phone can't be changed here.".freeze

    def self.call(provider:, name:, phone:, country:)
      owner = provider.owner
      raise Invalid, ACTIVATED unless owner && owner.status == "invited"

      full_name = parse("Name is invalid.") { CoachApp::Input.full_name(name) }
      e164 = parse("Phone is invalid.") { CoachApp::Input.phone(phone, country.presence || "EG") }
      raise Invalid, "Phone already registered." if Admin::ProviderCreation.phone_taken?(e164, except_user_id: owner.id)

      owner.update!(name: full_name, phone: e164)
      owner
    rescue ActiveRecord::RecordNotUnique
      raise Invalid, "Phone already registered."
    rescue ActiveRecord::RecordInvalid => e
      raise Invalid, e.record.errors.full_messages.to_sentence
    end

    def self.parse(message)
      yield
    rescue ApiError
      raise Invalid, message
    end
    private_class_method :parse
  end
end
