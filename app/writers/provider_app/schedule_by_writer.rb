# Query shape: one versioned update of the provider row. Locks: none (the update checks the row's xmin). Approved with the A4 plan
# by the project owner 2026-12-23.
# A4 review fix 3 (2026-12-23): the provider row is taken FOR NO KEY UPDATE first (the lock the update takes anyway, one statement
# earlier), then the update checks again, in its own statement, that no weekly time has a session ahead. A first academy-wide save
# holds the same row while it adds its times (WeeklyTimesWriter#lock_place): the switch waits for it and then sees its sessions,
# which a check inside the waiting update itself would not (READ COMMITTED re-checks only the row, not the other tables).
module ProviderApp
  # A4: saves who an academy's timetable belongs to.
  class ScheduleByWriter
    Changed = Class.new(StandardError)

    # `version`: the provider row's xmin when it was read. Nothing saved and Changed when the row changed since, or when a weekly
    # time got a session ahead meanwhile (the context then says so: 409).
    def self.save!(provider_id:, version:, schedule_by:)
      binds = { id: provider_id, version: version.to_s, value: schedule_by, now: Time.current }
      ActiveRecord::Base.transaction { lock_and_update(binds) }
    end

    def self.lock_and_update(binds)
      connection = ActiveRecord::Base.lease_connection
      connection.select_value(ActiveRecord::Base.sanitize_sql_array([ "SELECT id FROM providers WHERE id = :id FOR NO KEY UPDATE", binds ]), "Schedule by lock")
      statement = ActiveRecord::Base.sanitize_sql_array([ <<~SQL, binds ])
        UPDATE providers p SET schedule_by = :value, updated_at = :now
        WHERE p.id = :id AND p.xmin::text = :version
          AND NOT EXISTS (
            SELECT 1 FROM availability_rules r
            WHERE r.provider_id = p.id
              AND EXISTS (SELECT 1 FROM session_slots s WHERE s.rule_id = r.id AND s.starts_at >= :now AND s.status <> 'cancelled')
          )
      SQL
      # `update`, not `exec_update`: it also empties the query cache, so the provider read again after the save is the new one.
      raise Changed unless connection.update(statement, "Schedule by") == 1
    end
    private_class_method :lock_and_update
  end
end
