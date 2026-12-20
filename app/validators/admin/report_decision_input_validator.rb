module Admin
  class ReportDecisionInputValidator
    OUTCOMES = %w[hidden fine].freeze

    def self.call!(params)
      raise ApiError.new(400, "validation failed") unless OUTCOMES.include?(params[:outcome])

      params[:outcome]
    end
  end
end
