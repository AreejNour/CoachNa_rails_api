# TEMPORARY (notification service, Task 18; remove in Task 15): the three code requests as they were before Task 18, each
# sending the code directly (CoachApp::OtpSender.deliver) instead of queueing it. Copied unchanged from
# ProviderApp::Signup.request_otp, ProviderApp::Activation.request_otp and PasswordReset.request_code/deliver, for the
# codes comparison (test/notify/codes_compare_test.rb).
module OldNotify
  module CodeSend
    def self.provider_signup(phone:, country:, lang: nil)
      AppFeature.require_any!(*AppFeature::KIND_KEYS.values)
      e164 = CoachApp::Input.phone(phone, country)
      ProviderApp::Signup.send(:refuse_registered, e164)

      otp = ProviderApp::Otp.create(e164)
      CoachApp::OtpSender.deliver(e164, otp[:code], lang)
      { expiresInSeconds: otp[:expires_in_seconds], devCode: (otp[:code] unless Rails.env.production?) }.compact
    end

    def self.provider_activation(phone:, country:, lang: nil)
      e164 = CoachApp::Input.phone(phone, country)
      ProviderApp::Activation.send(:find_invited!, e164)

      otp = ProviderApp::Otp.create(e164)
      CoachApp::OtpSender.deliver(e164, otp[:code], lang)
      { expiresInSeconds: otp[:expires_in_seconds], devCode: (otp[:code] unless Rails.env.production?) }.compact
    end

    def self.password_reset(phone: nil, country: nil, email: nil, lang: nil)
      by, value = PasswordReset.send(:target, phone, country, email)
      otp = PasswordReset.send(:otp_for, by).create(value)
      reset_deliver(by, value, otp[:code], lang) if PasswordReset.send(:accounts, by, value).any?
      { expiresInSeconds: otp[:expires_in_seconds], devCode: (otp[:code] unless Rails.env.production?) }.compact
    end

    def self.reset_deliver(by, value, code, lang)
      return CoachApp::OtpSender.deliver(value, code, lang) if by == :phone

      CoachApp::Outbox.enqueue_and_publish_after_commit!(
        kind: "email", payload: { to: value, template: "password_reset_code", data: { code: code } }
      )
    rescue ApiError => error
      Rails.logger.warn("[password_reset] code not sent: #{error.message}")
    end
  end
end
