module CoachApp
  # A signed-in coach or provider member changing their email. The address can reset a forgotten
  # password, so a different one needs the current password, like a password change does.
  module EmailChange
    def self.call!(account, email:, current_password:)
      email = Input.email(email)
      # Locked and re-read, so a password reset finishing at the same moment ends the old password here too.
      account.with_lock do
        next if email == account.email

        check!(account, email, current_password)
        account.update!(email: email)
      end
      account
    rescue ActiveRecord::RecordNotUnique
      raise ApiError.new(409, "email already registered")
    end

    # Raises unless `email` (already parsed; the account locked by the caller) may become this account's address.
    def self.check!(account, email, current_password)
      unless current_password.is_a?(String) && Password.verify(current_password, account.password_hash)
        raise ApiError.new(422, "wrong_password")
      end
      raise ApiError.new(409, "email already registered") if account.class.email_taken?(email, except_id: account.id)
    end
  end
end
