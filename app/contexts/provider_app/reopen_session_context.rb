# Query shape: one query, the session by its id (session_slots_pkey) and whether its weekly time is open (availability_rules_pkey).
# Locks: none; the save checks the row's version. As the other one-session changes (FinishSessionContext), C plan Task 4.
module ProviderApp
  # C: what opening one session again needs. Nil when the provider has no session with that id.
  class ReopenSessionContext < ApplicationContext
    Loaded = Data.define(:id, :version, :status, :starts_at, :booked_count, :decided, :open_time)

    SQL = <<~SQL.freeze
      SELECT s.id, s.xmin::text AS version, s.status, s.starts_at, s.booked_count, s.kind IS NOT NULL AS decided,
             COALESCE((SELECT cardinality(r.kinds) > 1 OR cardinality(r.audiences) > 1 FROM availability_rules r WHERE r.id = s.rule_id), false) AS open_time
      FROM session_slots s
      WHERE s.id = CAST(:session_id AS uuid) AND s.provider_id = :provider_id
    SQL

    def self.load(provider_id:, session_id:)
      row = rows(SQL, provider_id: provider_id, session_id: session_id).first or return
      starts_at = row["starts_at"].is_a?(String) ? Time.zone.parse(row["starts_at"]) : row["starts_at"]
      Loaded.new(**row.symbolize_keys, starts_at: starts_at)
    end
  end
end
