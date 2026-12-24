module ProviderApp
  # Packages per branch: a branch's prices are saved only on the provider's own branch.
  class BranchSinglePricesRulesValidator
    def self.call!(loaded)
      raise ApiError.new(404, "not found") unless loaded
    end
  end
end
