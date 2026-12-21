require "net/http"

module CoachApp
  # Sends sign-up codes. SMS_DRIVER=console (default) writes the code to the log, like the Node API's
  # console driver; SMS_DRIVER=meta sends it as a WhatsApp authentication template straight through Meta's
  # Cloud API (the cheapest: Meta's price only); SMS_DRIVER=whatsapp does the same through Twilio, and
  # SMS_DRIVER=twilio sends an SMS.
  module OtpSender
    DRIVERS = %w[console twilio whatsapp meta].freeze
    # What SMS_DRIVER=meta needs: the Meta business's system-user token, the WhatsApp number's id, and the app
    # links the invites carry. The templates are found by name (Meta::TEMPLATES).
    META_SETTINGS = %w[META_WHATSAPP_TOKEN META_WHATSAPP_PHONE_NUMBER_ID COACH_APP_IOS_URL COACH_APP_ANDROID_URL].freeze
    # Everything SMS_DRIVER=whatsapp needs besides the Twilio account SID and token: the WhatsApp
    # sender, the code templates (shared with coaches_api), the invite templates and the app links
    # the invites carry.
    WHATSAPP_SETTINGS = %w[
      TWILIO_WHATSAPP_FROM TWILIO_WHATSAPP_CONTENT_SID_AR TWILIO_WHATSAPP_CONTENT_SID_EN
      TWILIO_WHATSAPP_INVITE_COACH_SID TWILIO_WHATSAPP_INVITE_OWNER_SID
      COACH_APP_IOS_URL COACH_APP_ANDROID_URL
    ].freeze
    TIMEOUT_SECONDS = 10

    # `lang` ("ar" or "en"; anything else means "ar") picks the WhatsApp template's language.
    def self.deliver(phone, code, lang = "ar")
      case driver
      when "twilio" then Twilio.send_code(phone, code)
      when "whatsapp" then WhatsApp.send_code(phone, code, lang)
      when "meta" then Meta.send_code(phone, code, lang)
      else
        Rails.logger.info("[otp] code for #{phone}: #{code}")
      end
    end

    INVITE_TEMPLATES = {
      coach_invite: "TWILIO_WHATSAPP_INVITE_COACH_SID",
      owner_ready: "TWILIO_WHATSAPP_INVITE_OWNER_SID"
    }.freeze

    # Tells someone an account was made for them and how to get the coach app (see InviteText).
    # WhatsApp sends the kind's template (1 = provider name, 2 = iPhone link, 3 = Android link); SMS
    # sends the text; the console driver logs it.
    def self.deliver_invite(phone, kind:, provider_name:)
      kind = kind.to_sym
      raise ArgumentError, "unknown invite kind #{kind.inspect}" unless INVITE_TEMPLATES.key?(kind)

      case driver
      when "whatsapp"
        WhatsApp.post_template(phone, ENV.fetch(INVITE_TEMPLATES[kind]), {
          # Meta refuses variables with line breaks, tabs or long runs of spaces.
          "1" => provider_name.to_s.squish, "2" => InviteText.link("COACH_APP_IOS_URL"), "3" => InviteText.link("COACH_APP_ANDROID_URL")
        })
      when "meta"
        Meta.post_template(phone, Meta::TEMPLATES.fetch(kind), "ar",
                           [ provider_name.to_s.squish, InviteText.link("COACH_APP_IOS_URL"), InviteText.link("COACH_APP_ANDROID_URL") ])
      when "twilio" then Twilio.send_body(phone, InviteText.body(kind, provider_name))
      else Rails.logger.info("[invite] #{kind} for #{phone}: #{InviteText.body(kind, provider_name)}")
      end
    end

    # Run at boot: a half-configured Twilio driver should stop the app, not fail on the first sign-up.
    def self.validate_settings!
      raise "SMS_DRIVER must be one of #{DRIVERS.join(", ")} (got #{driver.inspect})" unless DRIVERS.include?(driver)
      if Rails.env.production? && driver == "console"
        raise "SMS_DRIVER must be meta, whatsapp or twilio in production (the console driver logs codes and phone numbers)"
      end
      return if driver == "console"

      if driver == "meta"
        META_SETTINGS.each { |name| raise "#{name} must be set when SMS_DRIVER=meta" if setting(name).nil? }
        return
      end

      required = %w[TWILIO_ACCOUNT_SID TWILIO_AUTH_TOKEN]
      required += WHATSAPP_SETTINGS if driver == "whatsapp"
      required.each do |name|
        raise "#{name} must be set when SMS_DRIVER=#{driver}" if setting(name).nil?
      end
      return if driver == "whatsapp"
      return unless setting("TWILIO_MESSAGING_SERVICE_SID").nil? && setting("TWILIO_FROM").nil?

      raise "TWILIO_MESSAGING_SERVICE_SID or TWILIO_FROM must be set when SMS_DRIVER=twilio"
    end

    def self.driver = (setting("SMS_DRIVER") || "console").downcase
    private_class_method :driver

    def self.setting(name) = ENV[name].to_s.strip.presence
    private_class_method :setting

    # One message to Twilio's Messages API. Logs the result with the number masked (never the code or
    # the token) and turns any failure into 502 "could not send code". `channel` names the log tag.
    module Http
      def self.post(form, phone, channel)
        response = request(form)
        if response.is_a?(Net::HTTPSuccess)
          Rails.logger.info("[#{channel}] sent sid=#{json(response)["sid"]} to=#{masked(phone)}")
        else
          fail_with(channel, response.code, json(response)["code"] || "-", phone)
        end
      rescue Net::OpenTimeout, Net::ReadTimeout, Timeout::Error, SystemCallError, SocketError, OpenSSL::SSL::SSLError,
             EOFError, IOError, Net::HTTPBadResponse
        fail_with(channel, "timeout", "-", phone)
      end

      def self.request(form)
        sid = ENV.fetch("TWILIO_ACCOUNT_SID").strip
        uri = URI("https://api.twilio.com/2010-04-01/Accounts/#{sid}/Messages.json")
        request = Net::HTTP::Post.new(uri)
        request.basic_auth(sid, ENV.fetch("TWILIO_AUTH_TOKEN").strip)
        request.set_form_data(form)

        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = true
        http.open_timeout = http.read_timeout = OtpSender::TIMEOUT_SECONDS
        http.request(request)
      end
      private_class_method :request

      def self.json(response)
        parsed = JSON.parse(response.body.to_s)
        parsed.is_a?(Hash) ? parsed : {}
      rescue JSON::ParserError
        {}
      end
      private_class_method :json

      def self.masked(phone) = "***#{phone.to_s[-3, 3]}"
      private_class_method :masked

      def self.fail_with(channel, status, twilio_code, phone)
        Rails.logger.warn("[#{channel}] twilio failed status=#{status} code=#{twilio_code} to=#{masked(phone)}")
        raise ApiError.new(502, "could not send code")
      end
      private_class_method :fail_with
    end

    module Twilio
      def self.send_code(phone, code)
        minutes = (ENV.fetch("OTP_TTL_SECONDS", 300).to_i / 60.0).ceil
        send_body(phone, "CoachNa code: #{code}. Valid #{minutes} minutes. رمز CoachNa: #{code}")
      end

      def self.send_body(phone, body)
        Http.post(form(phone, body), phone, "sms")
      end

      def self.form(phone, body)
        service = ENV["TWILIO_MESSAGING_SERVICE_SID"].to_s.strip
        sender = service.empty? ? ["From", ENV.fetch("TWILIO_FROM").strip] : ["MessagingServiceSid", service]
        { "To" => phone, "Body" => body, sender[0] => sender[1] }
      end
      private_class_method :form
    end

    # WhatsApp template messages straight through Meta's WhatsApp Cloud API, found by template name and language as approved in
    # WhatsApp Manager. The same names as coaches_api's otp/meta-whatsapp.ts. Logs the result with the number masked (never the
    # code or the token); any failure is 502 "could not send code".
    module Meta
      GRAPH = "https://graph.facebook.com/v23.0".freeze
      TEMPLATES = { code: "coachna_code", coach_invite: "coachna_coach_invite", owner_ready: "coachna_owner_ready" }.freeze

      # The authentication template's "Copy code" button carries the code too.
      def self.send_code(phone, code, lang)
        lang = WhatsApp::LANGUAGES.include?(lang.to_s) ? lang.to_s : "ar"
        post_template(phone, TEMPLATES[:code], lang, [ code ], code_button: code)
      end

      def self.post_template(phone, name, lang, params, code_button: nil)
        components = [ { type: "body", parameters: params.map { { type: "text", text: _1.to_s.squish } } } ]
        components << { type: "button", sub_type: "url", index: "0", parameters: [ { type: "text", text: code_button } ] } if code_button
        body = { messaging_product: "whatsapp", to: phone.to_s.gsub(/\D/, ""), type: "template",
                 template: { name: name, language: { code: lang }, components: components } }
        response = request(body)
        answer = json(response)
        return Rails.logger.info("[whatsapp] meta sent id=#{answer.dig("messages", 0, "id")} to=#{masked(phone)}") if response.is_a?(Net::HTTPSuccess)

        fail_with(response.code, answer.dig("error", "code") || "-", phone)
      rescue Net::OpenTimeout, Net::ReadTimeout, Timeout::Error, SystemCallError, SocketError, OpenSSL::SSL::SSLError,
             EOFError, IOError, Net::HTTPBadResponse
        fail_with("timeout", "-", phone)
      end

      def self.request(body)
        uri = URI("#{GRAPH}/#{ERB::Util.url_encode(ENV.fetch("META_WHATSAPP_PHONE_NUMBER_ID").strip)}/messages")
        request = Net::HTTP::Post.new(uri, "Content-Type" => "application/json", "Authorization" => "Bearer #{ENV.fetch("META_WHATSAPP_TOKEN").strip}")
        request.body = body.to_json
        http = Net::HTTP.new(uri.host, uri.port)
        http.use_ssl = true
        http.open_timeout = http.read_timeout = OtpSender::TIMEOUT_SECONDS
        http.request(request)
      end
      private_class_method :request

      def self.json(response)
        parsed = JSON.parse(response.body.to_s)
        parsed.is_a?(Hash) ? parsed : {}
      rescue JSON::ParserError
        {}
      end
      private_class_method :json

      def self.masked(phone) = "***#{phone.to_s[-3, 3]}"
      private_class_method :masked

      def self.fail_with(status, meta_code, phone)
        Rails.logger.warn("[whatsapp] meta failed status=#{status} code=#{meta_code} to=#{masked(phone)}")
        raise ApiError.new(502, "could not send code")
      end
      private_class_method :fail_with
    end

    # WhatsApp template messages through Twilio: `whatsapp:` addresses, an approved template
    # (ContentSid) and its variables (ContentVariables, JSON).
    module WhatsApp
      LANGUAGES = %w[ar en].freeze

      def self.send_code(phone, code, lang)
        lang = LANGUAGES.include?(lang.to_s) ? lang.to_s : "ar"
        post_template(phone, ENV.fetch("TWILIO_WHATSAPP_CONTENT_SID_#{lang.upcase}"), { "1" => code })
      end

      def self.post_template(phone, content_sid, variables)
        form = {
          "To" => address(phone),
          "From" => address(ENV.fetch("TWILIO_WHATSAPP_FROM")),
          "ContentSid" => content_sid.to_s.strip,
          "ContentVariables" => variables.to_json
        }
        Http.post(form, phone, "whatsapp")
      end

      # `whatsapp:+…`, whether or not the number already carries the prefix.
      def self.address(number)
        number = number.to_s.strip
        number.start_with?("whatsapp:") ? number : "whatsapp:#{number}"
      end
      private_class_method :address
    end
  end
end
