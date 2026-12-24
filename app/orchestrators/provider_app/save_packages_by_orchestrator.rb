module ProviderApp
  # Packages per branch: a provider chooses one list of packages and prices for every branch, or each branch its own.
  class SavePackagesByOrchestrator
    ATTEMPTS = 3

    # `input`: from PackagesByInputValidator.
    def self.call(provider_id:, input:)
      attempts = 0
      begin
        attempts += 1
        # Load
        loaded = PackagesByContext.load(provider_id: provider_id)
        # Decide
        PackagesByRulesValidator.call!(loaded, input)
        # Save
        PackagesByWriter.save!(provider_id: provider_id, version: loaded.version, packages_by: input.packages_by)
      rescue PackagesByWriter::Changed
        raise ApiError.new(409, "changed, try again") if attempts == ATTEMPTS

        retry
      end
    end
  end
end
