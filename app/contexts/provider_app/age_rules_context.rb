# Query shape: two plain queries by provider_id: (1) the place with its sports (provider_sports primary key); (2) its age rules,
# their own small query (provider_age_rules_provider_idx), the same read every booking path uses. Rules loaded with their own
# query: decision (B), approved by the project owner 2026-12-23 (docs/superpowers/plans/2026-12-22-b-age-rules.md, Task 0).
# Lock: the save takes the place's row FOR NO KEY UPDATE before this read (AgeRulesWriter.lock_place!, L1, approved 2026-12-23).
module ProviderApp
  # B: what saving a place's age rules needs: the place, the sports it offers, and the rules it has now.
  class AgeRulesContext < ApplicationContext
    Loaded = Data.define(:place, :sport_ids, :rules)

    PLACE_SQL = <<~SQL.freeze
      SELECT p.id, p.kind, p.status,
             (SELECT COALESCE(jsonb_agg(ps.sport_id), '[]') FROM provider_sports ps WHERE ps.provider_id = p.id)::text AS sport_ids
      FROM providers p WHERE p.id = :provider_id
    SQL

    RULES_SQL = <<~SQL.freeze
      SELECT r.id, r.sport_id, s.key AS sport, r.min_age, r.max_age, r.private_ok, r.group_ok, r.with_adults_ok
      FROM provider_age_rules r LEFT JOIN sports s ON s.id = r.sport_id
      WHERE r.provider_id = :provider_id
      ORDER BY r.sport_id IS NOT NULL, s.position, s.key, r.min_age
    SQL

    class << self
      # Nil when there is no such place.
      def load(provider_id:)
        place = rows(PLACE_SQL, provider_id: provider_id).first
        return nil unless place

        Loaded.new(place: place.except("sport_ids"), sport_ids: JSON.parse(place["sport_ids"]), rules: rules(provider_id))
      end

      # The place's rules as the apps show them: [{ id, sportId, sport (key), min, max, private, group, withAdults }].
      def rules(provider_id)
        rows(RULES_SQL, provider_id: provider_id).map do |r|
          { id: r["id"], sportId: r["sport_id"], sport: r["sport"], min: r["min_age"], max: r["max_age"],
            private: r["private_ok"], group: r["group_ok"], withAdults: r["with_adults_ok"] }
        end
      end
    end
  end
end
