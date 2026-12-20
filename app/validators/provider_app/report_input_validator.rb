module ProviderApp
  # The request to report a client's message, or a review about the place.
  class ReportInputValidator
    Input = Data.define(:type, :id, :reason, :details)

    def self.call!(params)
      type, id, reason, details = params.values_at(:type, :id, :reason, :details)
      raise ApiError.new(400, "validation failed") unless ContentReport::TARGET_TYPES.include?(type) && ContentReport::REASONS.include?(reason) &&
                                                          id.is_a?(String) && id.match?(ApplicationContext::UUID) && (details.nil? || details.is_a?(String))

      details = CoachApp::Input.clean_text(details.to_s).strip.presence
      raise ApiError.new(400, "validation failed") if details && details.length > ContentReport::MAX_DETAILS

      Input.new(type: type, id: id, reason: reason, details: details)
    end
  end
end
