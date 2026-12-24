module ProviderApp
  # Packages per branch: the owner sets a branch's single-session prices.
  class SaveBranchSinglePricesOrchestrator
    ATTEMPTS = 3

    # `input`: from BranchSinglePricesInputValidator.
    def self.call(provider_id:, input:)
      attempts = 0
      begin
        attempts += 1
        # Load
        loaded = BranchSinglePricesContext.load(provider_id: provider_id, branch_id: input.branch_id)
        # Decide
        BranchSinglePricesRulesValidator.call!(loaded)
        # Save
        BranchSinglePricesWriter.save!(provider_id: provider_id, branch_id: loaded.id, version: loaded.version, changes: input.changes)
      rescue BranchSinglePricesWriter::Changed
        raise ApiError.new(409, "changed, try again") if attempts == ATTEMPTS

        retry
      end
    end
  end
end
