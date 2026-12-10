module Admin
  # Fixes an owner's details. While the owner is still invited (has not activated in the coach app),
  # name, phone and email may change, with the same one-phone-one-type rule as creation. Once they
  # have activated, the phone is their login and the name theirs to keep, so only the email changes.
  module ProviderOwnerUpdate
    class Invalid < StandardError; end

    NO_OWNER = "This provider has no owner.".freeze
    ACTIVATED = "The owner has already activated; their name and phone can't be changed here.".freeze

    def self.call(provider:, name: nil, phone: nil, country: nil, email: nil)
      owner = provider.owner
      raise Invalid, NO_OWNER unless owner

      attrs = {}
      attrs[:email] = parse_email(email) unless email.nil?
      if owner.status != "invited"
        raise Invalid, ACTIVATED if name_or_phone_changed?(owner, name, phone, country)
      else
        attrs[:name] = parse("Name is invalid.") { CoachApp::Input.full_name(name) }
        attrs[:phone] = parse("Phone is invalid.") { CoachApp::Input.phone(phone, country.presence || "EG") }
        raise Invalid, "Phone already registered." if Admin::ProviderCreation.phone_taken?(attrs[:phone], except_user_id: owner.id)
      end
      if attrs[:email] && GymUser.where.not(id: owner.id).exists?(email: attrs[:email])
        raise Invalid, "Email already registered."
      end

      owner.update!(attrs) if attrs.any?
      owner
    rescue ActiveRecord::RecordNotUnique => e
      raise Invalid, e.message.include?("email") ? "Email already registered." : "Phone already registered."
    rescue ActiveRecord::RecordInvalid => e
      raise Invalid, e.record.errors.full_messages.to_sentence
    end

    # An activated owner's form sends only the email; a name or phone that differs is refused.
    def self.name_or_phone_changed?(owner, name, phone, country)
      return true if !name.nil? && name.to_s.strip != owner.name.to_s
      return false if phone.nil?

      CoachApp::Input.phone(phone, country.presence || "EG") != owner.phone
    rescue ApiError
      true
    end
    private_class_method :name_or_phone_changed?

    # Blank clears the email (it is optional).
    def self.parse_email(value)
      return nil if value.blank?

      parse("Email is invalid.") { CoachApp::Input.email(value) }
    end
    private_class_method :parse_email

    def self.parse(message)
      yield
    rescue ApiError
      raise Invalid, message
    end
    private_class_method :parse
  end
end
