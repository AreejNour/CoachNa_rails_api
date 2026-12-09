module ProviderApp
  # Provider sign-up codes (account_type "provider"). Logic lives in PhoneOtp.
  Otp = PhoneOtp.new("provider")
end
