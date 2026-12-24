# Query shape: one query, the branch row by its primary key (branches_pkey) and the provider, with its version. Approved by
# the project owner 2026-12-24 (Task 0, P-Q3). Locks: none; the save checks the row's version (BranchSinglePricesWriter).
module ProviderApp
  # Packages per branch: what saving a branch's single-session prices needs.
  class BranchSinglePricesContext < ApplicationContext
    # Nil when the branch isn't the provider's.
    Loaded = Data.define(:id, :version)

    SQL = <<~SQL.freeze
      SELECT b.id, b.xmin::text AS version FROM branches b WHERE b.id = :id AND b.provider_id = :provider_id
    SQL

    def self.load(provider_id:, branch_id:)
      return nil unless branch_id.match?(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/)

      found = rows(SQL, id: branch_id, provider_id: provider_id).first
      found && Loaded.new(**found.symbolize_keys)
    end
  end
end
