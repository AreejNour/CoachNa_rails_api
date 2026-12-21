module Admin
  # One sport on the Features page: which sport, and shown ("1") or hidden ("0").
  class SportSwitchInputValidator
    Input = Data.define(:sport, :shown)

    def self.call!(params)
      raise ApiError.new(404, "sport not found") unless ProviderApp::Sports::KEYS.include?(params[:sport])
      raise ApiError.new(400, "validation failed") unless %w[0 1].include?(params[:enabled])

      Input.new(sport: params[:sport], shown: params[:enabled] == "1")
    end
  end
end
