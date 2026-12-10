module ProviderApp
  # What a client pays for one session without a package (a "single session"), for group and for
  # private (1 person) sessions. The owner sets it, with the same permission and statuses as packages.
  class SinglePricesController < BaseController
    # JSON wrapping would nest the body under "single_price"; the keys are read from the top level.
    wrap_parameters false

    FIELDS = { groupPiastres: :single_group_price_piastres, privatePiastres: :single_private_price_piastres }.freeze

    def update
      raise ApiError.new(403, "single sessions not available") unless %w[trainer academy].include?(current_provider.kind)

      authorize!("packages.manage")
      present = FIELDS.keys.select { |key| params.key?(key) }
      CoachApp::Input.invalid! if present.empty?
      attrs = present.to_h { |key| [ FIELDS[key], price(params[key]) ] }
      current_provider.update!(attrs)
      render_success({ singlePrices: ProviderJson.single_prices(current_provider) })
    end

    private

    # null clears; otherwise a positive whole number of piastres.
    def price(value)
      return nil if value.nil?

      CoachApp::Input.invalid! unless value.is_a?(Integer) && value.between?(1, Admin::SinglePrices::MAX_PIASTRES)
      value
    end
  end
end
