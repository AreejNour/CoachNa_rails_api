module Admin
  # One switch on the Features page: which feature, and on ("1") or off ("0").
  class FeatureInputValidator
    Input = Data.define(:key, :enabled)

    def self.call!(params)
      raise ApiError.new(404, "feature not found") unless AppFeature::KEYS.include?(params[:key])
      raise ApiError.new(400, "validation failed") unless %w[0 1].include?(params[:enabled])

      Input.new(key: params[:key], enabled: params[:enabled] == "1")
    end
  end
end
