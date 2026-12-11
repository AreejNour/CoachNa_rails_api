module Admin
  # The two optional single-session prices an admin types in EGP (what a client pays for one
  # session without a package). Blank means "not offered"; otherwise a positive amount with at
  # most two decimals, stored in piastres.
  module SinglePrices
    FIELDS = { group: "Single group session price", private: "Single private session price" }.freeze
    # Largest price either side accepts (the column is a 32-bit integer).
    MAX_PIASTRES = 100_000_000

    # => piastres, or nil for blank. Raises ArgumentError for anything else.
    def self.parse(value)
      text = value.to_s.strip
      return nil if text.empty?
      raise ArgumentError unless text.match?(/\A\d{1,7}(\.\d{1,2})?\z/)

      piastres = (BigDecimal(text) * 100).to_i
      raise ArgumentError unless piastres.between?(1, MAX_PIASTRES)

      piastres
    end

    # { group: piastres|nil, private: piastres|nil } and the error messages for the bad fields.
    def self.parse_params(group, private_value)
      errors = []
      prices = { group: group, private: private_value }.to_h do |key, raw|
        [ key, parse(raw) ]
      rescue ArgumentError
        errors << "#{FIELDS[key]} must be a positive amount in EGP, like 150 or 150.50."
        [ key, nil ]
      end
      [ prices, errors ]
    end
  end
end
