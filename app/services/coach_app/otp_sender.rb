require "net/http"

module CoachApp
  # Sends sign-up codes. SMS_DRIVER=console (default) writes the code to the log, like the Node API's
  # console driver; SMS_DRIVER=twilio sends it through Twilio's Messages API.
  module OtpSender
    DRIVERS = %w[console twilio].freeze
    TIMEOUT_SECONDS = 10

    def self.deliver(phone, code)
      if driver == "twilio"
        Twilio.send_code(phone, code)
      else
        Rails.logger.info("[otp] code for #{phone}: #{code}")
      end
    end

    # Sends a plain text message (not a code), e.g. an invite. Console logs it; Twilio sends the body as is.
    def self.deliver_text(phone, body)
      if driver == "twilio"
        Twilio.send_body(phone, body)
      else
        Rails.logger.info("[sms] text for #{phone}: #{body}")
      end
    end

    # Run at boot: a half-configured Twilio driver should stop the app, not fail on the first sign-up.
    def self.validate_settings!
      raise "SMS_DRIVER must be one of #{DRIVERS.join(", ")} (got #{driver.inspect})" unless DRIVERS.include?(driver)
      raise "SMS_DRIVER must be twilio in production (the console driver logs codes and phone numbers)" if Rails.env.production? && driver != "twilio"
      return unless driver == "twilio"

      %w[TWILIO_ACCOUNT_SID TWILIO_AUTH_TOKEN].each do |name|
        raise "#{name} must be set when SMS_DRIVER=twilio" if setting(name).nil?
      end
      return unless setting("TWILIO_MESSAGING_SERVICE_SID").nil? && setting("TWILIO_FROM").nil?

      raise "TWILIO_MESSAGING_SERVICE_SID or TWILIO_FROM must be set when SMS_DRIVER=twilio"
    end

    def self.driver = (setting("SMS_DRIVER") || "console").downcase
    private_class_method :driver

    def self.setting(name) = ENV[name].to_s.strip.presence
    private_class_method :setting

    module Twilio
      def self.send_code(phone, code)
        minutes = (ENV.fetch("OTP_TTL_SECONDS", 300).to_i / 60.0).ceil
        send_body(phone, "CoachNa code: #{code}. Valid #{minutes} minutes. رمز CoachNa: #{code}")
      end

      def self.send_body(phone, body)
        response = post(phone, body)
        if response.is_a?(Net::HTTPSuccess)
          Rails.logger.info("[sms] sent sid=#{json(response)["sid"]} to=#{masked(phone)}")
        else
          fail_with(response.code, json(response)["code"] || "-", phone)
        end
      rescue Net::OpenTimeout, Net::ReadTimeout, Timeout::Error, SystemCallError, SocketError, OpenSSL::SSL::SSLError
        fail_with("timeout", "-", phone)
      end

      def self.post(phone, body)
        sid = ENV.fetch("TWILIO_ACCOUNT_SID").strip
        uri = URI("https://api.twilio.com/2010-04-01/Accounts/#{sid}/Messages.json")
        request = Net::HTTP::Post.new(uri)
        request.basic_auth(sid, ENV.fetch("TWILIO_AUTH_TOKEN").strip)
        request.set_form_data(form(phone, body))

        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = true
        http.open_timeout = http.read_timeout = OtpSender::TIMEOUT_SECONDS
        http.request(request)
      end
      private_class_method :post

      def self.form(phone, body)
        service = ENV["TWILIO_MESSAGING_SERVICE_SID"].to_s.strip
        sender = service.empty? ? ["From", ENV.fetch("TWILIO_FROM").strip] : ["MessagingServiceSid", service]
        { "To" => phone, "Body" => body, sender[0] => sender[1] }
      end
      private_class_method :form

      def self.json(response)
        parsed = JSON.parse(response.body.to_s)
        parsed.is_a?(Hash) ? parsed : {}
      rescue JSON::ParserError
        {}
      end
      private_class_method :json

      def self.masked(phone) = "***#{phone.to_s[-3, 3]}"
      private_class_method :masked

      def self.fail_with(status, twilio_code, phone)
        Rails.logger.warn("[sms] twilio failed status=#{status} code=#{twilio_code} to=#{masked(phone)}")
        raise ApiError.new(502, "could not send code")
      end
      private_class_method :fail_with
    end
  end
end
