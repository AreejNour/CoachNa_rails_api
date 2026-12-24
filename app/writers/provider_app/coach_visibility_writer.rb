# Query shape: one versioned update of the provider row. Locks: none (the update checks the row's xmin).
# Locks: also the academy's provider_sports rows (documents mark), approved 2026-12-23.
module ProviderApp
  # A1: saves whether an academy shows its coaches to clients.
  class CoachVisibilityWriter
    Changed = Class.new(StandardError)

    # `version`: the provider row's xmin when it was read. Nothing saved and Changed when the row changed since.
    def self.save!(provider_id:, version:, show:)
      statement = ActiveRecord::Base.sanitize_sql_array([ <<~SQL, { id: provider_id, version: version.to_s, show: show, now: Time.current } ])
        UPDATE providers SET show_coaches = :show, updated_at = :now WHERE id = :id AND xmin::text = :version
      SQL
      # `update`, not `exec_update`: it also empties the query cache, so the provider read again after the save is the new one.
      # A3: hidden or shown changes who holds each set, so the mark is refreshed last, in the same transaction.
      ActiveRecord::Base.transaction do
        raise Changed unless ActiveRecord::Base.lease_connection.update(statement, "Coach visibility") == 1

        DocumentsMark.refresh!(provider_id: provider_id)
      end
    end
  end
end
