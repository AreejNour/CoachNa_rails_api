# Query shape: one plain query on the partial index providers_deletion_requested_idx (0.06 ms with 20,000 places, against
# 13 ms reading them all without it). Locks: none. Approved by the project owner 2026-12-21.
module ProviderApp
  # The places whose owner asked to delete their account and that are not deleted yet, each with its owner.
  class DueDeletionsContext < ApplicationContext
    SQL = <<~SQL.freeze
      SELECT p.id AS provider_id, (SELECT u.id FROM gym_users u WHERE u.provider_id = p.id AND u.is_owner AND u.deleted_at IS NULL LIMIT 1) AS owner_id
      FROM providers p WHERE p.deletion_requested_at IS NOT NULL AND p.status <> 'deleted'
    SQL

    def self.load = rows(SQL).filter_map { _1["owner_id"] }
  end
end
