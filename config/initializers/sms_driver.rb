# SMS_DRIVER=twilio needs its credentials; fail at boot instead of on the first sign-up.
Rails.application.config.after_initialize { CoachApp::OtpSender.validate_settings! }
