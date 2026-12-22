module CoachApp
  # WhatsApp messages that are not sign-up codes (invites, notices), sent as approved templates straight through Meta's
  # WhatsApp Cloud API from the business's own number. Kept apart from the codes: SMS_DRIVER picks how codes go (Akedly,
  # say), WHATSAPP_DRIVER=meta sends these through Meta whatever SMS_DRIVER is. Left out, they go through Meta only when
  # SMS_DRIVER=meta, and otherwise to the log.
  #
  # Use: WhatsappMessages.send_template(phone, name: "coachna_coach_invite", lang: "ar", params: [ "Nile Swim", url_ios, url_android ])
  # The template must be approved in WhatsApp Manager under that name and language, with as many {{n}} as params.
  module WhatsappMessages
    DRIVERS = %w[meta].freeze
    SETTINGS = %w[META_WHATSAPP_TOKEN META_WHATSAPP_PHONE_NUMBER_ID].freeze

    def self.enabled? = driver == "meta" || setting("SMS_DRIVER")&.downcase == "meta"

    # Sends one template message. Returns true when Meta took it, false when it was not sent (Meta is off, refused it or did
    # not answer); never raises, so a message that fails does not fail the request that sent it. The log has the number
    # masked, never the values (they can hold names and links).
    def self.send_template(phone, name:, lang: "ar", params: [])
      unless enabled?
        Rails.logger.info("[whatsapp] not set up; #{name} (#{lang}) to ***#{phone.to_s[-3, 3]}")
        return false
      end
      OtpSender::Meta.post_template(phone, name, lang.to_s, params)
      true
    rescue ApiError
      false # already logged by OtpSender::Meta with Meta's status and error code
    end

    # Run at boot with the code settings: WHATSAPP_DRIVER=meta without its token or number id should stop the app.
    def self.validate_settings!
      return if driver.nil?
      raise "WHATSAPP_DRIVER must be one of #{DRIVERS.join(", ")} (got #{driver.inspect})" unless DRIVERS.include?(driver)

      SETTINGS.each { |name| raise "#{name} must be set when WHATSAPP_DRIVER=meta" if setting(name).nil? }
      nil
    end

    def self.driver = setting("WHATSAPP_DRIVER")&.downcase
    private_class_method :driver

    def self.setting(name) = ENV[name].to_s.strip.presence
    private_class_method :setting
  end
end
