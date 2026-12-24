# Query shape: one query, the provider row with its version, whether it has an active session package (EXISTS through
# index_provider_packages_on_provider_id) and how many active branches it has (index_branches_on_provider_id). Measured in
# Task 0 (0.24 ms on coacha_measure_big) and approved by the project owner 2026-12-24. Locks: none; the save checks the row's
# version and takes the provider row (PackagesByWriter).
module ProviderApp
  # Packages per branch: what changing a provider's `packages_by` needs.
  class PackagesByContext < ApplicationContext
    # Nil when the provider is gone.
    Loaded = Data.define(:id, :kind, :version, :packages_by, :active_packages, :active_branches)

    SQL = <<~SQL.freeze
      SELECT p.id, p.kind, p.xmin::text AS version, p.packages_by,
             EXISTS (
               SELECT 1 FROM provider_packages pp
               WHERE pp.provider_id = p.id AND pp.archived_at IS NULL AND pp.session_count IS NOT NULL
             ) AS active_packages,
             (SELECT count(*) FROM branches b WHERE b.provider_id = p.id AND b.status = 'active')::int AS active_branches
      FROM providers p WHERE p.id = :provider_id
    SQL

    def self.load(provider_id:)
      found = rows(SQL, provider_id: provider_id).first
      found && Loaded.new(**found.symbolize_keys)
    end
  end
end
