module ProviderApp
  # A1: the request to show or hide an academy's coaches: `showCoaches` must be true or false.
  class CoachVisibilityInputValidator
    Input = Data.define(:show)

    def self.call!(params)
      show = params[:showCoaches]
      raise ApiError.new(400, "validation failed") unless show == true || show == false

      Input.new(show: show)
    end
  end
end
