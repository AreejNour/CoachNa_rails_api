# Query shape: three plain queries: the place, its weekly times of a type no longer offered, and its sessions ahead (with whether
# anyone holds each). Measured on the busiest place of the large copy (60 weekly times, 399 sessions ahead): 2.4 ms against 13.4 ms
# for one query with CTEs. Locks: none here; the save checks each row's version (xmin) instead (WeeklyTimesWriter). Both
# approved by the project owner 2026-12-22 (docs/superpowers/plans/2026-12-22-step-14-part-3.md, E1 and E3).
module ProviderApp
  # What changing the session types a place offers needs: its weekly times of a removed type and every session it has ahead, as
  # WeeklyTimesDto reads them. With all four types offered nothing is rewritten, so only the place is read.
  class PlaceAudienceContext < ApplicationContext
    Week = WeeklyTimesContext
    # `version`: the place's row version, so the save can see whether somebody changed it meanwhile.
    Loaded = Data.define(:version, :week)

    PLACE_SQL = "SELECT xmin::text AS row_version FROM providers WHERE id = :provider_id".freeze

    # A NULL type is never rewritten, as `where.not(audience: list)` never matched it.
    TIMES_SQL = <<~SQL.freeze
      SELECT r.*, r.xmin::text AS row_version FROM availability_rules r
      WHERE r.provider_id = :provider_id AND r.audience <> ALL (CAST(:audiences AS text[]))
    SQL

    # Sessions in ANY status: a cancelled one, or one moved away from a coming date (rule_starts_at), keeps its date taken.
    SESSIONS_SQL = <<~SQL.freeze
      SELECT s.*, s.xmin::text AS row_version, b.* FROM session_slots s
      CROSS JOIN LATERAL (
        SELECT count(*) > 0 AS any_booking, COALESCE(bool_or(status = 'booked'), false) AS booked,
               COALESCE(bool_or(status IN ('booked', 'pending_payment')), false) AS held
        FROM bookings WHERE slot_id = s.id
      ) b
      WHERE s.provider_id = :provider_id AND (s.starts_at >= :now OR (s.rule_id = ANY (CAST(:time_ids AS uuid[])) AND s.rule_starts_at >= :now))
    SQL

    class << self
      # `audiences`: the new list, already checked. Nil when the place is gone.
      def load(provider_id:, audiences:, now:)
        place = rows(PLACE_SQL, provider_id: provider_id).first
        return nil unless place

        rewrite = audiences.size < Provider::AUDIENCES.size
        times = rewrite ? rows(TIMES_SQL, provider_id: provider_id, audiences: "{#{audiences.join(",")}}") : []
        sessions = rewrite ? rows(SESSIONS_SQL, provider_id: provider_id, now: now, time_ids: uuid_list(times.pluck("id"))) : []
        Loaded.new(version: place["row_version"], week: week(times, sessions, now))
      end

      private

      def week(times, sessions, now)
        Week::Loaded.new(
          now: now, branch_id: nil, coach_id: nil, branches: [], members: [], assigned_ids: [], roles: [], coach_sports: {}, place_sports: [], sport_keys: {},
          versions: (times + sessions).to_h { [ _1["id"], _1["row_version"] ] },
          bookings: sessions.to_h { [ _1["id"], Week::Bookings.new(any: _1["any_booking"], booked: _1["booked"], held: _1["held"]) ] },
          times: times.map { AvailabilityRule.instantiate(_1.except("row_version")) },
          sessions: sessions.map { SessionSlot.instantiate(_1.except("row_version", "any_booking", "booked", "held")) }
        )
      end
    end
  end
end
