# Query shape: two queries: (1) the request with its booking, session, subscription, place, owner, the session's coach and
# branch, the client, and whether the coach takes clients; (2) the coach's other open sessions at the new time, and for a move
# the coach's open private ones at exactly that time. Measured on the large copy: 0.2 + 0.2 ms, against 6.8-14.7 ms for one
# query. Locks: none here; the save locks the request and the coach's calendar only (ReplacementWriter). Both approved by the
# project owner 2026-12-22 (docs/superpowers/plans/2026-12-22-step-14-part-3.md, E2 and E4).
module ProviderApp
  # What a coach's "yes" to a client's request for another time needs.
  class ReplacementContext < ApplicationContext
    # `request`, `booking`, `session`, `subscription`: rows as hashes, each with its `version` (xmin). `calendar`: the coach's
    # other open sessions over the new time, by start. `targets`: for a move, the coach's open private sessions at exactly the
    # new time that a client can still take, by id.
    Loaded = Data.define(:request, :booking, :session, :subscription, :provider, :owner_id, :owner_name, :coach, :client, :branch_name, :takes_clients,
                         :calendar, :targets)

    REQUEST_SQL = <<~SQL.freeze
      SELECT to_jsonb(r) AS request, to_jsonb(b) AS booking, to_jsonb(s) AS session, to_jsonb(su) AS subscription,
             p.id AS provider_id, p.name AS provider_name, p.kind AS provider_kind, o.id AS owner_id, o.name AS owner_name,
             co.id AS coach_id, co.name AS coach_name, co.status AS coach_status, c.full_name AS client_name, br.name AS branch_name,
             coach_takes_clients(s.provider_id, s.coach_id, s.sport_id) AS takes_clients
      FROM (SELECT r.*, r.xmin::text AS version FROM session_replacement_requests r WHERE r.id = :request_id AND r.provider_id = :provider_id) r
      CROSS JOIN LATERAL (SELECT b.*, b.xmin::text AS version FROM bookings b WHERE b.id = r.booking_id OFFSET 0) b
      CROSS JOIN LATERAL (SELECT s.*, s.xmin::text AS version FROM session_slots s WHERE s.id = b.slot_id OFFSET 0) s
      CROSS JOIN LATERAL (SELECT id, name, kind FROM providers WHERE id = r.provider_id OFFSET 0) p
      LEFT JOIN LATERAL (SELECT su.*, su.xmin::text AS version FROM subscriptions su WHERE su.id = b.subscription_id OFFSET 0) su ON true
      LEFT JOIN LATERAL (SELECT id, name FROM gym_users WHERE provider_id = p.id AND is_owner LIMIT 1) o ON true
      LEFT JOIN LATERAL (SELECT id, name, status FROM gym_users WHERE id = s.coach_id OFFSET 0) co ON true
      LEFT JOIN LATERAL (SELECT full_name FROM clients WHERE id = r.client_id OFFSET 0) c ON true
      LEFT JOIN LATERAL (SELECT name FROM branches WHERE id = s.branch_id OFFSET 0) br ON true
    SQL

    # As CoachCalendar.slots: standing, open, the coach's (the owner is both no coach and their own id, except at an academy, where
    # no coach is nobody yet, A4), not the session itself.
    CALENDAR_SQL = <<~SQL.freeze
      SELECT s.*, s.xmin::text AS version, br.name AS branch_name,
             (s.kind = 'private' AND s.starts_at = :starts_at AND s.ends_at = :ends_at AND s.closed_at IS NULL AND s.booked_count < s.capacity
               AND (CAST(:sport_id AS uuid) IS NULL OR s.sport_id = CAST(:sport_id AS uuid))) AS target
      FROM session_slots s
      LEFT JOIN LATERAL (SELECT name FROM branches WHERE id = s.branch_id OFFSET 0) br ON true
      WHERE s.provider_id = :provider_id AND s.status = 'open' AND (s.closed_at IS NULL OR s.booked_count > 0) AND s.id <> :session_id
        AND (s.coach_id = ANY (CAST(:coach_ids AS uuid[])) OR (:owner_coach AND s.coach_id IS NULL))
        AND s.starts_at < :ends_at AND s.ends_at > :starts_at
      ORDER BY s.starts_at, s.id
    SQL

    class << self
      def load(provider_id:, request_id:)
        row = (rows(REQUEST_SQL, provider_id: provider_id, request_id: uuid(request_id)).first if uuid(request_id))
        return nil unless row

        request, session = JSON.parse(row["request"]), JSON.parse(row["session"])
        owner_id = row["owner_id"]
        owner_coach = row["provider_kind"] != "academy" && (session["coach_id"].nil? || session["coach_id"] == owner_id)
        calendar = rows(CALENDAR_SQL, provider_id: provider_id, session_id: session["id"], starts_at: request["starts_at"], ends_at: request["ends_at"],
                                      sport_id: session["sport_id"], owner_coach: owner_coach, coach_ids: uuid_list([ session["coach_id"], (owner_id if owner_coach) ]))
        Loaded.new(request: request, booking: JSON.parse(row["booking"]), session: session, subscription: row["subscription"] && JSON.parse(row["subscription"]),
                   provider: { id: row["provider_id"], name: row["provider_name"], kind: row["provider_kind"] }, owner_id: owner_id, owner_name: row["owner_name"],
                   coach: row["coach_id"] && { id: row["coach_id"], name: row["coach_name"], status: row["coach_status"] },
                   client: { id: request["client_id"], name: row["client_name"] }, branch_name: row["branch_name"], takes_clients: row["takes_clients"],
                   calendar: calendar, targets: calendar.select { _1["target"] }.sort_by { _1["id"] })
      end
    end
  end
end
