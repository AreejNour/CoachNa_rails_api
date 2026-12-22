# Query shape: four plain queries: (1) the coach and their place; (2) the place's sessions ahead, with whether anyone booked or
# holds each; (3) the place's weekly times; (4) the members' sports, the catalog packages and the sports of the packages clients
# still use. Measured on the large copy (a coach with 12 weekly times and 96 sessions ahead): 3.6 ms against 12.1 ms for one
# query with CTEs, and 169 queries and 146 ms today. Locks: none here (RemoveCoachWriter). Approved by the project owner
# 2026-12-22 (docs/superpowers/plans/2026-12-22-step-9-remove-coach.md, G1 and G2).
module ProviderApp
  # What removing an academy coach needs, all of it read before anything changes.
  class RemoveCoachContext < ApplicationContext
    # `coach`, `sessions`, `times`, `packages`: rows as hashes, each with its `version` (xmin). `members`: every member with
    # their sport ids in the sports' position order. `sport_order`: sport id => position for the packages' list. `live_sports`:
    # the sport of each active package purchase that still has sessions to use.
    Loaded = Data.define(:now, :coach, :place, :sessions, :times, :members, :sport_order, :packages, :live_sports)

    COACH_SQL = <<~SQL.freeze
      SELECT m.*, m.xmin::text AS version, p.kind AS place_kind, p.xmin::text AS place_version
      FROM gym_users m JOIN providers p ON p.id = m.provider_id
      WHERE m.id = :coach_id AND m.provider_id = :provider_id
    SQL

    # Sessions in any status from now on: the removal and the sports that follow work on all of them.
    SESSIONS_SQL = <<~SQL.freeze
      SELECT s.id, s.coach_id, s.rule_id, s.status, s.starts_at, s.booked_count, s.sport_id, s.closed_at, s.rescheduled_at, s.coach_changed_at,
             s.xmin::text AS version, b.any_booking, b.held_booking
      FROM session_slots s
      CROSS JOIN LATERAL (
        SELECT count(*) > 0 AS any_booking, COALESCE(bool_or(status IN ('booked', 'pending_payment')), false) AS held_booking
        FROM bookings WHERE slot_id = s.id
      ) b
      WHERE s.provider_id = :provider_id AND s.starts_at >= :now
    SQL

    TIMES_SQL = "SELECT id, coach_id, published, sport_id, xmin::text AS version FROM availability_rules WHERE provider_id = :provider_id".freeze

    SPORTS_SQL = <<~SQL.freeze
      SELECT
        (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', g.id, 'is_owner', g.is_owner, 'coaches', g.coaches, 'status', g.status,
                  'sports', (SELECT COALESCE(jsonb_agg(cs.sport_id ORDER BY sp.position), '[]') FROM coach_sports cs JOIN sports sp ON sp.id = cs.sport_id
                             WHERE cs.gym_user_id = g.id))), '[]')
         FROM gym_users g WHERE g.provider_id = :provider_id) AS members,
        (SELECT COALESCE(jsonb_object_agg(id, jsonb_build_array(position, name_en)), '{}') FROM sports) AS sport_order,
        (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'sport_id', sport_id, 'version', xmin::text)), '[]')
         FROM provider_packages WHERE provider_id = :provider_id AND archived_at IS NULL AND session_count IS NOT NULL) AS packages,
        (SELECT COALESCE(jsonb_agg(sport_id), '[]') FROM subscriptions
         WHERE provider_id = :provider_id AND partner_type = 'training' AND status = 'active' AND sport_id IS NOT NULL
           AND provider_package_id IS NOT NULL AND ends_at > :now AND sessions_used < sessions_total) AS live_sports
    SQL

    class << self
      # Nil when the coach is not a member of this place.
      def load(provider_id:, coach_id:, now:)
        coach = rows(COACH_SQL, provider_id: provider_id, coach_id: uuid(coach_id)).first
        return nil unless coach

        sports = rows(SPORTS_SQL, provider_id: provider_id, now: now).first
        Loaded.new(now: now, coach: coach, place: { id: provider_id, kind: coach.delete("place_kind"), version: coach.delete("place_version") },
                   sessions: rows(SESSIONS_SQL, provider_id: provider_id, now: now), times: rows(TIMES_SQL, provider_id: provider_id),
                   members: JSON.parse(sports["members"]), sport_order: JSON.parse(sports["sport_order"]), packages: JSON.parse(sports["packages"]),
                   live_sports: JSON.parse(sports["live_sports"]))
      end
    end
  end
end
