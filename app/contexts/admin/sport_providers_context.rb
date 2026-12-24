# Query shape: one query, owner decision 2026-12-24 (milestone 4, docs/superpowers/plans/2026-12-24-admin-provider-tabs-data.md):
# approved places per sport. It reads provider_sports and the approved providers whole, because a count for every sport needs
# every row (2.5 ms on 2,000 places; an index-only read exists and takes 1.6 ms when forced) — this whole read was approved.
module Admin
  # How many approved academies and private coaches teach each sport: { sport_id => count }.
  class SportProvidersContext < ApplicationContext
    SQL = <<~SQL.freeze
      SELECT ps.sport_id, count(*) AS places
      FROM provider_sports ps JOIN providers p ON p.id = ps.provider_id AND p.status = 'approved' AND p.kind IN ('academy', 'trainer')
      GROUP BY ps.sport_id
    SQL

    def self.load = rows(SQL).to_h { [ _1["sport_id"], _1["places"].to_i ] }
  end
end
