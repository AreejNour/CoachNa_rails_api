# Query shape: one query, the provider row with its version and whether a weekly time of it has a session ahead (EXISTS through
# availability_rules_provider_branch_idx (or index_availability_rules_on_provider_id) and index_session_slots_on_rule_id_starts_at). Measured in A4 Task 0 and approved
# with the plan by the project owner 2026-12-23. Locks: none; the save checks the row's version (ScheduleByWriter).
module ProviderApp
  # A4: what changing an academy's `schedule_by` needs.
  class ScheduleByContext < ApplicationContext
    # `future_times`: a weekly time of the provider still has a session that isn't cancelled from `now` on. Nil when the
    # provider is gone.
    Loaded = Data.define(:id, :kind, :version, :future_times)

    SQL = <<~SQL.freeze
      SELECT p.id, p.kind, p.xmin::text AS version,
             EXISTS (
               SELECT 1 FROM availability_rules r
               WHERE r.provider_id = p.id
                 AND EXISTS (SELECT 1 FROM session_slots s WHERE s.rule_id = r.id AND s.starts_at >= :now AND s.status <> 'cancelled')
             ) AS future_times
      FROM providers p WHERE p.id = :provider_id
    SQL

    def self.load(provider_id:, now: Time.current)
      found = rows(SQL, provider_id: provider_id, now: now).first
      found && Loaded.new(**found.symbolize_keys)
    end
  end
end
