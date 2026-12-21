module Admin
  # One sport on the Features page: which sport (its key, from the URL), and shown ("1") or hidden ("0"). Whether the key is a
  # sport is the writer's answer: it changes no row for an unknown one.
  class SportSwitchInputValidator
    Input = Data.define(:sport, :shown)

    def self.call!(params)
      raise ApiError.new(404, "sport not found") unless params[:sport].is_a?(String) && params[:sport].present?
      raise ApiError.new(400, "validation failed") unless %w[0 1].include?(params[:enabled])

      Input.new(sport: params[:sport], shown: params[:enabled] == "1")
    end
  end
end
