module CoachApp
  # A signed-in coach or provider member changing their password. The current password must match;
  # then every other session ends. The asking device keeps its session when it sends its refresh token.
  module PasswordChange
    def self.call!(account, current_password:, new_password:, keep_refresh_token: nil)
      current = Input.text(current_password)
      replacement = Input.password(new_password)
      raise ApiError.new(422, "wrong_password") unless Password.verify(current, account.password_hash)

      account.with_lock do
        account.update!(password_hash: Password.digest(replacement))
        tokens_for(account).revoke_all_except(account.id, keep_refresh_token)
      end
      nil
    end

    def self.tokens_for(account) = account.is_a?(GymUser) ? ProviderApp::RefreshTokens : RefreshTokens
    private_class_method :tokens_for
  end
end
