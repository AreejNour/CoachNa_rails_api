module ProviderApp
  # A one-way mark of a phone number, kept when an account CoachNa had rejected, suspended or deactivated is deleted. It
  # tells whether a new sign-up has the same number; the number itself can't be read back without the app's secret.
  module PhoneMark
    def self.of(phone)
      return if phone.blank?

      OpenSSL::HMAC.hexdigest("SHA256", Rails.application.key_generator.generate_key("provider_app/phone_mark"), phone)
    end
  end
end
