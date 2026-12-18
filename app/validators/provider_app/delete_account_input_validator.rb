module ProviderApp
  # The request to delete one's account: the password, typed again. Only what the request itself says; whether the
  # account may go is for DeleteAccountRulesValidator. A refusal is a 400 "validation failed".
  class DeleteAccountInputValidator
    LENGTH = (1..200)
    Input = Data.define(:password)

    def self.call!(params)
      password = params[:password]
      CoachApp::Input.invalid!(:password) unless password.is_a?(String) && LENGTH.cover?(password.length)
      Input.new(password: password)
    end
  end
end
