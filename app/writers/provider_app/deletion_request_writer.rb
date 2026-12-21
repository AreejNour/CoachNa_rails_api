# Locks: none, approved by the project owner 2026-12-21. Each statement changes the place only if it is as it was read (xmin),
# or still waiting to be deleted.
module ProviderApp
  # Notes that a private coach or academy owner asked to delete their account, and takes it back ("Keep my account").
  class DeletionRequestWriter
    # The place changed since it was read: read again.
    Changed = Class.new(StandardError)

    def self.request!(provider_id:, version:, now:)
      touched = run(<<~SQL, id: provider_id, version: version, now: now)
        UPDATE providers SET deletion_requested_at = :now, updated_at = :now WHERE id = :id AND xmin::text = :version AND deletion_requested_at IS NULL
      SQL
      raise Changed unless touched == 1
    end

    # Whether there was a deletion to take back. A place already deleted stays deleted.
    def self.keep!(provider_id:, now:)
      run(<<~SQL, id: provider_id, now: now) == 1
        UPDATE providers SET deletion_requested_at = NULL, updated_at = :now WHERE id = :id AND deletion_requested_at IS NOT NULL AND status <> 'deleted'
      SQL
    end

    def self.run(statement, **binds) = ActiveRecord::Base.lease_connection.exec_update(ActiveRecord::Base.sanitize_sql_array([ statement, binds ]), "Deletion request")
    private_class_method :run
  end
end
