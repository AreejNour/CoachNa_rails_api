# SMS_DRIVER=whatsapp, meta or akedly needs its credentials; fail at boot instead of on the first sign-up. The same for WHATSAPP_DRIVER=meta
# (WhatsApp messages other than codes, through Meta), and CODE_QUEUE_KEY, which seals the codes in `code` outbox rows.
Rails.application.config.after_initialize do
  CoachApp::OtpSender.validate_settings!
  CoachApp::WhatsappMessages.validate_settings!
  CodeSeal.validate_settings!
end
