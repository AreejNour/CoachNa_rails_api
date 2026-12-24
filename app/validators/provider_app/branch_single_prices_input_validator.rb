module ProviderApp
  # Packages per branch: a branch's single-session prices. Each of `groupPiastres` and `privatePiastres` may be left out (kept),
  # null (not offered) or a whole number of piastres from 1 to Admin::SinglePrices::MAX_PIASTRES; at least one is sent.
  class BranchSinglePricesInputValidator
    FIELDS = { groupPiastres: :single_group_price_piastres, privatePiastres: :single_private_price_piastres }.freeze
    # `changes`: column => new value, only the keys sent.
    Input = Data.define(:branch_id, :changes)

    def self.call!(params)
      present = FIELDS.keys.select { |key| params.key?(key) }
      raise ApiError.new(400, "validation failed") if present.empty?

      Input.new(branch_id: params[:id].to_s, changes: present.to_h { |key| [ FIELDS[key], price(params[key]) ] })
    end

    def self.price(value)
      return nil if value.nil?
      raise ApiError.new(400, "validation failed") unless value.is_a?(Integer) && value.between?(1, Admin::SinglePrices::MAX_PIASTRES)

      value
    end
    private_class_method :price
  end
end
