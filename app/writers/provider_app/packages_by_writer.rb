# Query shape: the provider row taken FOR NO KEY UPDATE, then one versioned update that checks again, in its own statement,
# that no session package is on sale (index_provider_packages_on_provider_id). Locks: the provider row (L1, approved by the
# project owner 2026-12-24); a package save takes the same row FOR SHARE (PackagesController), so one waits for the other
# (about 3 ms measured in Task 0).
# The "2+ open branches" rule is checked in the rules validator only: a branch hidden at the same moment can let a provider
# with one open branch switch to per branch, which the spec allows anyway (review 2026-12-24, accepted).
module ProviderApp
  # Packages per branch: saves how a provider's packages and single-session prices are set.
  class PackagesByWriter
    Changed = Class.new(StandardError)

    # `version`: the provider row's xmin when it was read. Nothing saved and Changed when the row changed since, or when a
    # package went on sale meanwhile (the context then says so: 409).
    def self.save!(provider_id:, version:, packages_by:)
      binds = { id: provider_id, version: version.to_s, value: packages_by, now: Time.current }
      ActiveRecord::Base.transaction { lock_and_update(binds) }
    end

    def self.lock_and_update(binds)
      connection = ActiveRecord::Base.lease_connection
      connection.select_value(ActiveRecord::Base.sanitize_sql_array([ "SELECT id FROM providers WHERE id = :id FOR NO KEY UPDATE", binds ]), "Packages by lock")
      statement = ActiveRecord::Base.sanitize_sql_array([ <<~SQL, binds ])
        UPDATE providers p SET packages_by = :value, updated_at = :now
        WHERE p.id = :id AND p.xmin::text = :version
          AND (p.packages_by = :value OR NOT EXISTS (
            SELECT 1 FROM provider_packages pp
            WHERE pp.provider_id = p.id AND pp.archived_at IS NULL AND pp.session_count IS NOT NULL
          ))
      SQL
      # `update`, not `exec_update`: it also empties the query cache, so the provider read again after the save is the new one.
      raise Changed unless connection.update(statement, "Packages by") == 1
    end
    private_class_method :lock_and_update
  end
end
