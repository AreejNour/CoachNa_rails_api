# Query shape: two plain queries, the session with its coach by id, then its booked clients. Approved by the project owner
# 2026-12-22 (docs/superpowers/plans/2026-12-22-finished-sessions-and-calendar-db-plan.md, D1 option A).
module ProviderApp
  # Everything needed to mark one session as finished. The provider and the person are already loaded at login.
  class FinishSessionContext < ApplicationContext
    # `session`: nil when the provider has no session with that id. `version`: of its row. `places`: its booked clients.
    Loaded = Data.define(:session, :version, :places)
    Session = Data.define(:id, :provider_id, :coach_id, :kind, :status, :starts_at, :ends_at, :finished_at, :finished_by, :booked_count,
                          :coach_name, :coach_deleted_at)
    # `coming`: the client's answer to "are you coming?" ('yes', 'no' or nil).
    Place = Data.define(:id, :client_id, :child_id, :coming, :attendance)

    # F1: the session and its coach, looked up by id.
    SESSION_SQL = <<~SQL.freeze
      SELECT s.id, s.xmin::text AS version, s.provider_id, s.coach_id, s.kind, s.status, s.starts_at, s.ends_at,
             s.finished_at, s.finished_by, s.booked_count, c.name AS coach_name, c.deleted_at AS coach_deleted_at
      FROM session_slots s
      LEFT JOIN LATERAL (SELECT name, deleted_at FROM gym_users
                         WHERE id = s.coach_id AND provider_id = s.provider_id OFFSET 0) c ON true
      WHERE s.id = CAST(:session_id AS uuid) AND s.provider_id = :provider_id
    SQL

    # F2: who is booked in it, by `bookings_slot_idx`.
    PLACES_SQL = <<~SQL.freeze
      SELECT b.id, b.client_id, b.child_id, b.coming, b.attendance
      FROM bookings b
      WHERE b.slot_id = :session_id AND b.status = 'booked'
      ORDER BY b.client_id, b.created_at, b.id
    SQL

    TIMES = %w[starts_at ends_at finished_at coach_deleted_at].freeze

    class << self
      def load(provider_id:, session_id:)
        id = uuid(session_id)
        row = id && rows(SESSION_SQL, provider_id: provider_id, session_id: id).first
        return Loaded.new(session: nil, version: nil, places: []) unless row

        times = TIMES.to_h { [ _1, row[_1]&.then { |t| t.is_a?(String) ? Time.zone.parse(t) : t.in_time_zone } ] }
        session = Session.new(**row.except("version").merge(times).symbolize_keys)
        places = rows(PLACES_SQL, session_id: id).map { Place.new(**_1.symbolize_keys) }
        Loaded.new(session: session, version: row["version"], places: places)
      end
    end
  end
end
