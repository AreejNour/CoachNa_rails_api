# Query shape: three queries of plain rows, approved by the project owner 2026-12-19: the session with its coaches, its clients,
# and what the new coach has at that hour.
module ProviderApp
  # Everything needed to give one session to another coach.
  class SessionChangeContext < ApplicationContext
    # `session`: a SessionSlot with its branch and weekly time loaded, or nil. `version`, `new_coach_version`: of their rows. `new_coach`: nil
    # when nobody here has that id. `takes_clients`: whether a client could have chosen them for this sport. `bookings`: booked
    # or being paid for, by client, oldest first, each with its client. `at_that_hour`: the new coach's other open sessions.
    Loaded = Data.define(:session, :version, :owner, :coach, :new_coach, :new_coach_version, :takes_clients, :bookings, :at_that_hour)
    Other = Data.define(:id, :version, :kind, :starts_at, :booked_count, :branch_name)

    SESSION = %w[id branch_id coach_id rule_id starts_at ends_at kind status closed_at audience sport booked_count rule_starts_at].freeze
    PERSON = %w[id name status is_owner].freeze
    CANDIDATE = [ *PERSON, "coaches", "sports" ].freeze

    def self.columns(table, names, prefix) = names.map { "#{table}.#{_1} AS #{prefix}_#{_1}" }.join(", ")
    private_class_method :columns

    SESSION_SQL = <<~SQL.freeze
      SELECT #{columns("s", SESSION, "session")}, s.xmin::text AS version, p.name AS branch_name, r.published AS rule_published,
             #{columns("o", PERSON, "owner")}, #{columns("c", PERSON, "coach")}, #{columns("n", CANDIDATE, "new")}, n.xmin::text AS new_version,
             CASE WHEN n.id IS NOT NULL THEN coach_takes_clients(s.provider_id, n.id, CAST(s.sport AS text)) END AS takes_clients
      FROM session_slots s
      JOIN branches p ON p.id = s.branch_id
      LEFT JOIN availability_rules r ON r.id = s.rule_id
      LEFT JOIN LATERAL (SELECT * FROM gym_users WHERE provider_id = s.provider_id AND is_owner LIMIT 1) o ON true
      LEFT JOIN gym_users c ON c.id = COALESCE(s.coach_id, o.id) AND c.provider_id = s.provider_id
      LEFT JOIN gym_users n ON n.id = CAST(:coach_id AS uuid) AND n.provider_id = s.provider_id
      WHERE s.id = CAST(:session_id AS uuid) AND s.provider_id = :provider_id
    SQL

    # Each client is looked up by id (LATERAL ... OFFSET 0), so a long list doesn't read the whole table.
    BOOKINGS_SQL = <<~SQL.freeze
      SELECT b.id, b.status, b.client_id, c.full_name, c.email
      FROM bookings b
      CROSS JOIN LATERAL (SELECT * FROM clients WHERE id = b.client_id OFFSET 0) c
      WHERE b.slot_id = :session_id AND b.status IN ('booked', 'pending_payment')
      ORDER BY b.client_id, b.created_at, b.id
    SQL

    # What CoachCalendar.slots counts. The owner's sessions carry their id or no coach at all.
    OTHERS_SQL = <<~SQL.freeze
      SELECT s.id, s.xmin::text AS version, s.kind, s.starts_at, s.booked_count, p.name AS branch_name
      FROM session_slots s
      CROSS JOIN LATERAL (SELECT name FROM branches WHERE id = s.branch_id OFFSET 0) p
      WHERE s.provider_id = :provider_id AND s.status = 'open' AND (s.closed_at IS NULL OR s.booked_count > 0)
        AND (s.coach_id = :coach_id OR (:is_owner AND s.coach_id IS NULL))
        AND s.starts_at < :ends_at AND s.ends_at > :starts_at AND s.id <> :session_id
      ORDER BY s.starts_at, s.id
    SQL

    class << self
      # `coach_id`: who the session should go to, as sent.
      def load(provider_id:, session_id:, coach_id:)
        row = rows(SESSION_SQL, provider_id: provider_id, session_id: uuid(session_id), coach_id: uuid(coach_id)).first
        return Loaded.new(session: nil, version: nil, owner: nil, coach: nil, new_coach: nil, new_coach_version: nil, takes_clients: nil, bookings: [], at_that_hour: []) unless row

        session, new_coach = session(row), person(row, "new", CANDIDATE)
        Loaded.new(session: session, version: row["version"], owner: person(row, "owner"), coach: person(row, "coach"), new_coach: new_coach, new_coach_version: row["new_version"],
                   takes_clients: row["takes_clients"], bookings: rows(BOOKINGS_SQL, session_id: session.id).map { booking(_1) },
                   at_that_hour: new_coach ? others(provider_id, session, new_coach) : [])
      end

      private

      def session(row)
        session = SessionSlot.instantiate(SESSION.to_h { [ _1, row["session_#{_1}"] ] })
        session.association(:branch).target = Branch.instantiate("id" => session.branch_id, "name" => row["branch_name"])
        session.association(:rule).target = session.rule_id && AvailabilityRule.instantiate("id" => session.rule_id, "published" => row["rule_published"])
        session
      end

      def person(row, prefix, names = PERSON) = (GymUser.instantiate(names.to_h { [ _1, row["#{prefix}_#{_1}"] ] }) if row["#{prefix}_id"])

      def booking(row)
        booking = Booking.instantiate(row.slice("id", "status", "client_id"))
        booking.association(:client).target = Client.instantiate("id" => row["client_id"], "full_name" => row["full_name"], "email" => row["email"])
        booking
      end

      def others(provider_id, session, coach)
        rows(OTHERS_SQL, provider_id: provider_id, session_id: session.id, coach_id: coach.id, is_owner: coach.is_owner, starts_at: session.starts_at, ends_at: session.ends_at)
          .map { Other.new(**_1.symbolize_keys, starts_at: _1["starts_at"].in_time_zone) } # as a model gives it: "Z" in the answer
      end
    end
  end
end
