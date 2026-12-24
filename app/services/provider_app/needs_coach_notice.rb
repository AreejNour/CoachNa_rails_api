# Query shape: one UPDATE ... RETURNING of the sessions just booked, by primary key (session_slots_pkey), with providers_pkey,
# bookings_slot_id_idx and the owner by index_gym_users_on_provider_id. Locks: none of its own; it runs under the session row lock
# (or the coach-calendar lock) its booking path already holds. As Node's firstBookingNotices (coaches_api src/training/needs-coach.ts,
# A4 Task 7), approved with the A4 plan by the project owner 2026-12-23.
module ProviderApp
  # A4 review fixes 4 and 5: a Rails booking path (the owner booking a client straight in, a coach accepting a move) that is the
  # first paid booking of an academy session with no coach yet asks the owner to choose a coach, as the Node paths do. The same
  # statement sets the session's reminder stage to the one it is in now, so the next reminder is the next stage, not one at once.
  module NeedsCoachNotice
    SQL = <<~SQL.freeze
      WITH first AS (
        SELECT s.id,
               (SELECT g.id FROM gym_users g WHERE g.provider_id = s.provider_id AND g.is_owner AND g.status <> 'removed'
                ORDER BY g.created_at, g.id LIMIT 1) AS owner_id,
               CASE WHEN s.starts_at <= :now THEN 0
                    WHEN s.starts_at <= CAST(:now AS timestamptz) + interval '1 hour' THEN 4
                    WHEN s.starts_at <= CAST(:now AS timestamptz) + interval '2 hours' THEN 3
                    WHEN s.starts_at <= CAST(:now AS timestamptz) + interval '6 hours' THEN 2
                    WHEN CAST(:now AS timestamptz) >= (((s.starts_at AT TIME ZONE 'Africa/Cairo')::date - 1) + time '18:00') AT TIME ZONE 'Africa/Cairo' THEN 1
                    ELSE 0 END AS stage
        FROM session_slots s
        WHERE s.id = ANY (CAST(:slots AS uuid[])) AND s.coach_id IS NULL AND s.status = 'open'
          AND EXISTS (SELECT 1 FROM providers p WHERE p.id = s.provider_id AND p.kind = 'academy')
          AND NOT EXISTS (SELECT 1 FROM bookings b WHERE b.slot_id = s.id AND b.status = 'booked' AND b.id <> ALL (CAST(:mine AS uuid[])))
      )
      UPDATE session_slots s SET needs_coach_reminded = GREATEST(s.needs_coach_reminded, f.stage)
      FROM first f
      WHERE s.id = f.id AND f.owner_id IS NOT NULL
      RETURNING s.id, s.starts_at, f.owner_id
    SQL

    # The owner's "choose a coach" requests (Notify.row / Notify.many! hashes) for `slot_ids` whose only paid bookings are
    # `booking_ids` (this booking's own). Call it after the bookings are saved `booked`.
    def self.first_booking!(slot_ids:, booking_ids:, now: Time.current, known_to: nil)
      slots, mine = slot_ids.compact.uniq, booking_ids.compact
      return [] if slots.empty? || mine.empty?

      statement = ActiveRecord::Base.sanitize_sql_array([ SQL, { now: now, slots: "{#{slots.join(",")}}", mine: "{#{mine.join(",")}}" } ])
      ActiveRecord::Base.lease_connection.exec_query(statement, "Needs a coach").map do |row|
        starts_at = row["starts_at"].is_a?(String) ? Time.zone.parse(row["starts_at"]) : row["starts_at"]
        { type: "session.needs_coach", channels: %w[in_app push], to: { type: "provider", id: row["owner_id"] },
          refs: { slotId: row["id"] }, facts: { startsAt: starts_at.utc.iso8601(3) }, **(known_to ? { known_to: known_to } : {}) }
      end
    end
  end
end
