# SMS_DRIVER=twilio needs its credentials; fail at boot instead of on the first sign-up. The same for WHATSAPP_DRIVER=meta
# (WhatsApp messages other than codes, through Meta).
Rails.application.config.after_initialize do
  CoachApp::OtpSender.validate_settings!
  CoachApp::WhatsappMessages.validate_settings!
end
