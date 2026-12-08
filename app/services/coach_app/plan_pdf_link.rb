module CoachApp
  # Short-lived link to the in-app PDF viewer on the Node API. The token is the `plan_pdf`
  # JWT the Node API verifies (same secret and algorithm as the access tokens).
  module PlanPdfLink
    LIFETIME_SECONDS = 5 * 60

    def self.url(plan)
      base = ENV["PUBLIC_API_URL"].to_s.chomp("/")
      raise ApiError.new(503, "pdf viewer not configured") if base.blank?

      "#{base}/plan-pdf/view?t=#{token(plan.id)}"
    end

    def self.token(plan_id)
      now = Time.now.to_i
      JWT.encode({ sub: plan_id, type: "plan_pdf", iat: now, exp: now + LIFETIME_SECONDS },
                 ENV.fetch("JWT_ACCESS_SECRET").presence || raise(KeyError, "JWT_ACCESS_SECRET is empty"),
                 AccessToken::ALGORITHM)
    end
    private_class_method :token
  end
end
