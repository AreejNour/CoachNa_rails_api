# Lock: none. One UPDATE guarded on the row's version and on nobody being in it; when it matches nothing the orchestrator reads
# again, at most 3 times (C plan Task 4, the owner's "Reopen").
module ProviderApp
  # C: a decided, empty session of an open weekly time is undecided again: its next booking decides it.
  module ReopenSessionWriter
    Changed = Class.new(StandardError)

    SQL = <<~SQL.freeze
      UPDATE session_slots SET kind = :kind, audience = :audience, decided_at = :decided_at, capacity = :capacity, updated_at = :updated_at
      WHERE id = :id AND xmin::text = :version AND booked_count = 0 AND status = 'open'
    SQL

    # `row`: from ReopenSessionMapper.
    def self.save!(row)
      statement = ActiveRecord::Base.sanitize_sql_array([ SQL, row ])
      raise Changed unless ActiveRecord::Base.lease_connection.update(statement, "Reopen session") == 1
    end
  end
end
