# SMS_DRIVER=whatsapp, meta or akedly needs its credentials; fail at boot instead of on the first sign-up. The same for
# CODE_QUEUE_KEY, which seals the codes in `code` outbox rows. (The WhatsApp invites are sent by coaches_api's worker, which
# checks its own WhatsApp settings.)
Rails.application.config.after_initialize do
  CoachApp::OtpSender.validate_settings!
  CodeSeal.validate_settings!
end
