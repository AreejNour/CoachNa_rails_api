module ProviderApp
  # B: whether this place may save these age rules: it exists, it is an academy or a private coach (403 otherwise), and every
  # sport named is one it offers (409 otherwise).
  class AgeRulesRulesValidator
    KINDS = %w[trainer academy].freeze

    def self.call!(context, input)
      raise ApiError.new(404, "not found") unless context
      raise ApiError.new(403, "age rules not available") unless KINDS.include?(context.place["kind"])
      raise ApiError.new(409, "sport not offered") unless (input.sport_ids - context.sport_ids).empty?
    end
  end
end
