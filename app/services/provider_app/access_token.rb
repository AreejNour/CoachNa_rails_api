module ProviderApp
  # Provider access tokens. Signed with the shared JWT_ACCESS_SECRET but carry type "provider", so a
  # coach or client token can never authenticate a provider route.
  # The subject is a gym_user id (not a provider id).
  module AccessToken
    ALGORITHM = "HS256"
    LIFETIME_SECONDS = 15 * 60

    def self.sign(gym_user_id)
      now = Time.now.to_i
      JWT.encode({ sub: gym_user_id, type: "provider", iat: now, exp: now + LIFETIME_SECONDS }, secret, ALGORITHM)
    end

    # The gym_user id, or nil unless the token is valid, unexpired and a provider's.
    def self.verify(token)
      return unless token.is_a?(String)

      payload, = JWT.decode(token, secret, true, algorithm: ALGORITHM)
      payload["sub"] if payload["type"] == "provider" && payload["sub"].is_a?(String) && payload["exp"]
    rescue JWT::DecodeError
      nil
    end

    def self.secret
      ENV.fetch("JWT_ACCESS_SECRET").presence || raise(KeyError, "JWT_ACCESS_SECRET is empty")
    end
    private_class_method :secret
  end
end
