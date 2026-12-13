module CoachApp
  # A signed-in coach or provider member changing their email. The address can reset a forgotten
  # password, so a different one needs the current password, like a password change does.
  module EmailChange
    def self.call!(account, email:, current_password:)
      email = Input.email(email)
      return account if email == account.email

      check!(account, email, current_password)
      account.update!(email: email)
      account
    rescue ActiveRecord::RecordNotUnique
      raise ApiError.new(409, "email already registered")
    end

    # Raises unless `email` (already parsed) may become this account's address.
    def self.check!(account, email, current_password)
      unless current_password.is_a?(String) && Password.verify(current_password, account.password_hash)
        raise ApiError.new(422, "wrong_password")
      end
      raise ApiError.new(409, "email already registered") if account.class.email_taken?(email, except_id: account.id)
    end
  end
end
