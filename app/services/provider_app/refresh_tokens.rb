module ProviderApp
  # Single-use provider refresh tokens. The table stores only a digest.
  # All operations are keyed to gym_user_id (not provider_id).
  module RefreshTokens
    LIFETIME = 30.days

    def self.issue(gym_user_id)
      token = SecureRandom.urlsafe_base64(32)
      ProviderRefreshToken.create!(gym_user_id: gym_user_id, token: digest(token), expires_at: LIFETIME.from_now)
      token
    end

    # The owning gym_user's id, or nil. One statement, so two simultaneous refreshes can't both win.
    def self.rotate(presented)
      return unless presented.is_a?(String)

      ProviderRefreshToken.with_connection do |connection|
        connection.exec_query(
          "DELETE FROM provider_refresh_tokens WHERE token = $1 AND expires_at > now() RETURNING gym_user_id",
          "Rotate refresh token",
          [ digest(presented) ]
        ).rows.dig(0, 0)
      end
    end

    def self.revoke(presented)
      ProviderRefreshToken.where(token: digest(presented)).delete_all if presented.is_a?(String)
      nil
    end

    def self.revoke_all(gym_user_id)
      ProviderRefreshToken.where(gym_user_id: gym_user_id).delete_all
      nil
    end

    # Ends every session of a member but the one holding `kept` (none kept when it isn't theirs or is nil).
    def self.revoke_all_except(gym_user_id, kept)
      scope = ProviderRefreshToken.where(gym_user_id: gym_user_id)
      scope = scope.where.not(token: digest(kept)) if kept.is_a?(String)
      scope.delete_all
      nil
    end

    def self.digest(token)
      Digest::SHA256.hexdigest(token)
    end
    private_class_method :digest
  end
end
