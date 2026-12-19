module ProviderApp
  # The request to delete one's account: the password, typed again, and `cancelBooked`: how many booked sessions the person
  # saw would be cancelled with it (not sent the first time). Only what the request itself says; whether the
  # account may go is for DeleteAccountRulesValidator. A refusal is a 400 "validation failed".
  class DeleteAccountInputValidator
    LENGTH = (1..200)
    BOOKED = (0..100_000)
    Input = Data.define(:password, :cancel_booked)

    def self.call!(params)
      password = params[:password]
      CoachApp::Input.invalid!(:password) unless password.is_a?(String) && LENGTH.cover?(password.length)
      cancel_booked = params[:cancelBooked]
      CoachApp::Input.invalid!(:cancel_booked) unless cancel_booked.nil? || (cancel_booked.is_a?(Integer) && BOOKED.cover?(cancel_booked))
      Input.new(password: password, cancel_booked: cancel_booked)
    end
  end
end
