module CoachApp
  # A signed-in coach changing their password. The current password must match; then every other
  # session ends. The asking device keeps its session when it sends its refresh token.
  module PasswordChange
    def self.call!(coach, current_password:, new_password:, keep_refresh_token: nil)
      current = Input.text(current_password)
      replacement = Input.password(new_password)
      raise ApiError.new(422, "wrong_password") unless Password.verify(current, coach.password_hash)

      coach.with_lock do
        coach.update!(password_hash: Password.digest(replacement))
        RefreshTokens.revoke_all_except(coach.id, keep_refresh_token)
      end
      nil
    end
  end
end
