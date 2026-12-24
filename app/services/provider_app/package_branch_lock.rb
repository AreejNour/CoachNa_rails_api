module ProviderApp
  # Packages per branch, for the admin's package save (M4-Q2, approved by the project owner 2026-12-24): the same lock L1 and
  # the same "branch fixed once sold" rule as ProviderApp::PackagesController, which keeps its own copy as M1 wrote it.
  module PackageBranchLock
    # Lock L1: the provider row FOR SHARE, so a package is never saved while packages_by changes (PackagesByWriter takes it
    # FOR NO KEY UPDATE); the setting is read after the lock and yielded. Gyms keep their packages as before (no branch).
    def self.locked(provider)
      return yield("academy") if provider.kind == "gym"

      ActiveRecord::Base.transaction do
        packages_by = ActiveRecord::Base.lease_connection.select_value(
          ActiveRecord::Base.sanitize_sql_array([ "SELECT packages_by FROM providers WHERE id = ? FOR SHARE", provider.id ]),
          "Packages by share lock"
        )
        yield packages_by
      end
    end

    # Query shape: EXISTS on subscriptions_provider_package_idx (0.24 ms, M1 Task 0). Approved 2026-12-24. Same accepted risk
    # as the coach app (a checkout committing between this check and the update).
    def self.sold?(pkg) = Subscription.where(provider_package_id: pkg.id).exists?

    def self.sold_branch_fixed!(pkg, branch_id)
      return if pkg.branch_id == branch_id
      return unless sold?(pkg)

      raise ApiError.new(409, "The branch can't change after a sale.")
    end
  end
end
