# Query shape: two queries of plain rows, approved by the project owner 2026-12-18. The first (with CTEs) finds the sessions,
# the second their bookings. One query would need JSON, which is slower for a long list. 2026-12-21 (sports table, D1): the first
# joins `sports` in its outer select only, for the key the app gets; `sports` (11 rows) is read whole on purpose.
module ProviderApp
  # A provider's sessions between two dates that have clients, with everything SessionRowDto shows, oldest first.
  class SessionListContext < ApplicationContext
    # `sessions`: SessionSlot models with their branch, coach, rule and bookings already loaded, and each booking's client,
    # child, latest replacement request and the booking the client switched to. Only the columns below are read.
    Loaded = Data.define(:sessions, :owner)

    SESSION = %w[id branch_id coach_id rule_id starts_at ends_at kind status closed_at audience whole_place covered sport_id capacity booked_count
                 cancelled_at cancelled_by cancel_reason rescheduled_from reschedule_note coach_changed_from_name coach_change_note
                 cancelled_by_admin rescheduled_by_admin coach_changed_by_admin finished_at finished_by].freeze
    BOOKING = %w[id slot_id client_id child_id status party_size attendance attendance_marked_at attendance_marked_by_admin
                 coming cancelled_by cancelled_at left_session created_at].freeze
    CHILD = %w[id client_id first_name date_of_birth gender allergies health_conditions coach_note people_of_determination].freeze
    REQUEST = %w[id booking_id status starts_at requested_by_type].freeze
    PERSON = %w[id name status].freeze
    PLACE = %w[id name].freeze
    NEW_SESSION = %w[id starts_at branch_id coach_id].freeze

    # "t.name AS branch_name": the columns of a joined table, told apart by `prefix`.
    def self.columns(table, names, prefix = nil) = names.map { "#{table}.#{_1}#{" AS #{prefix}_#{_1}" if prefix}" }.join(", ")
    private_class_method :columns

    # `owner`: who a session with no coach is (SessionList.stand_in): nobody at an academy (A4), where no coach means the academy
    # will choose. The provider's row is read by its id.
    OWNER_SQL = <<~SQL.freeze
      WITH owner AS MATERIALIZED (
        SELECT id, name, status FROM gym_users
        WHERE provider_id = :provider_id AND is_owner AND (SELECT kind FROM providers WHERE id = :provider_id) <> 'academy' LIMIT 1
      ),
    SQL

    # Every joined row is looked up by its id (LATERAL). `OFFSET 0` keeps Postgres from turning that into a plain join,
    # which reads the whole table once the list is long.
    # C (migration 0134): each session's place and decision, and what its weekly time allows (OPEN_TIMES, put in by `ready`).
    OPEN_SESSION = %w[place decided_at].freeze
    OPEN_TIMES = "/*open*/"
    SHOWN_SQL = <<~SQL.freeze
      SELECT #{columns("l", SESSION)}, #{columns("p", PLACE, "branch")}, #{columns("c", PERSON, "coach")},
             r.member_seats AS rule_member_seats, #{columns("o", PERSON, "owner")}, sp.key AS sport_key #{OPEN_TIMES}
      FROM listed l
      LEFT JOIN sports sp ON sp.id = l.sport_id
      CROSS JOIN LATERAL (SELECT * FROM branches WHERE id = l.branch_id OFFSET 0) p
      LEFT JOIN LATERAL (SELECT * FROM gym_users WHERE id = l.coach_id OFFSET 0) c ON true
      LEFT JOIN LATERAL (SELECT * FROM availability_rules WHERE id = l.rule_id OFFSET 0) r ON true
      LEFT JOIN owner o ON true
      ORDER BY l.starts_at, l.id
    SQL

    # Bookings are looked up session by session, so only this provider's are read. A session is listed when somebody is booked,
    # or when a booking was cancelled by the client or the staff (a client's cancel shows even on an open session). `added`:
    # also open one-off sessions ahead that nobody is in. A private coach's own sessions carry their id or no coach at all.
    SESSIONS_SQL = <<~SQL.freeze
      #{OWNER_SQL}
      listed AS MATERIALIZED (
        SELECT s.* FROM session_slots s
        CROSS JOIN LATERAL (
          SELECT COALESCE(bool_or(status = 'booked' OR cancelled_by IS NOT NULL), false) AS had_client FROM bookings WHERE slot_id = s.id
        ) b
        WHERE s.provider_id = :provider_id
          AND s.starts_at >= :from AND s.starts_at <= :to AND (:to_included OR s.starts_at < :to)
          AND (NOT :own_only OR s.coach_id = CAST(:own_coach_id AS uuid))
          AND (NOT :by_coach OR s.coach_id = CAST(:coach_id AS uuid)
               OR (s.coach_id IS NULL AND CAST(:coach_id AS uuid) = (SELECT id FROM owner)))
          AND (b.had_client OR (:added AND s.status = 'open' AND s.rule_id IS NULL AND s.starts_at >= :now
                                AND (s.closed_at IS NULL OR s.booked_count > 0)))
      )
      #{SHOWN_SQL}
    SQL

    ONE_SQL = <<~SQL.freeze
      #{OWNER_SQL}
      listed AS MATERIALIZED (SELECT * FROM session_slots WHERE id = :session_id AND provider_id = :provider_id)
      #{SHOWN_SQL}
    SQL

    BOOKINGS_SQL = <<~SQL.freeze
      SELECT #{columns("b", BOOKING)}, cl.full_name AS client_full_name, #{columns("k", CHILD, "child")}, #{columns("q", REQUEST, "request")},
             n.id AS switched_id, #{columns("t", NEW_SESSION, "new")}, #{columns("tp", PLACE, "new_place")}, #{columns("tc", PERSON, "new_coach")}
      FROM bookings b
      CROSS JOIN LATERAL (SELECT * FROM clients WHERE id = b.client_id OFFSET 0) cl
      LEFT JOIN LATERAL (SELECT * FROM client_children WHERE id = b.child_id OFFSET 0) k ON true
      LEFT JOIN LATERAL (
        SELECT * FROM session_replacement_requests WHERE booking_id = b.id ORDER BY created_at DESC LIMIT 1
      ) q ON true
      LEFT JOIN LATERAL (SELECT * FROM bookings WHERE switched_from = b.id OFFSET 0) n ON true
      LEFT JOIN LATERAL (SELECT * FROM session_slots WHERE id = n.slot_id OFFSET 0) t ON true
      LEFT JOIN LATERAL (SELECT * FROM branches WHERE id = t.branch_id OFFSET 0) tp ON true
      LEFT JOIN LATERAL (SELECT * FROM gym_users WHERE id = t.coach_id OFFSET 0) tc ON true
      WHERE b.slot_id = ANY (CAST(:session_ids AS uuid[]))
    SQL

    class << self
      # `window`: a Range of times. `own_coach_id`: only this coach's sessions (an academy coach's own list). `coach_id`: the
      # coach asked for; one that isn't an id finds nothing.
      def load(provider_id:, window:, coach_id: nil, own_coach_id: nil, added: false)
        found = rows(ready(SESSIONS_SQL), provider_id: provider_id, from: window.begin, to: window.end, to_included: !window.exclude_end?,
                                   own_only: !own_coach_id.nil?, own_coach_id: uuid(own_coach_id),
                                   by_coach: coach_id.present?, coach_id: uuid(coach_id), added: added, now: Time.current)
        loaded(found)
      end

      # One session of the provider, whoever is in it.
      def one(provider_id:, session_id:) = loaded(rows(ready(ONE_SQL), provider_id: provider_id, session_id: uuid(session_id)))

      private

      # The statement with C's columns (migration 0134), and the set of the session's weekly time (sets, migration 0136: the
      # owner's week shows a set's sessions together, "Session 1", "Session 2"; read from the row already joined by its id).
      def ready(statement)
        sets = ", r.set_id AS rule_set_id, r.set_place AS rule_set_place"
        statement.sub(OPEN_TIMES, ", #{columns("l", OPEN_SESSION)}, r.kinds AS rule_kinds, r.audiences AS rule_audiences#{sets}")
      end

      def loaded(found)
        return Loaded.new(sessions: [], owner: nil) if found.empty?

        bookings = rows(BOOKINGS_SQL, session_ids: uuid_list(found.map { _1["id"] })).map { booking(_1) }.group_by(&:slot_id)
        Loaded.new(sessions: found.map { session(_1, bookings.fetch(_1["id"], [])) }, owner: joined(GymUser, found.first, "owner", PERSON))
      end

      def session(row, bookings)
        rule = AvailabilityRule.instantiate({ "id" => row["rule_id"], "member_seats" => row["rule_member_seats"],
                                              **row.slice("rule_kinds", "rule_audiences", "rule_set_id", "rule_set_place").transform_keys { _1.delete_prefix("rule_") } }) if row["rule_id"]
        sport = Sport.instantiate("id" => row["sport_id"], "key" => row["sport_key"]) if row["sport_id"]
        with(SessionSlot.instantiate(row.slice(*SESSION, *OPEN_SESSION)), rule: rule, bookings: bookings, sport: sport,
             branch: joined(Branch, row, "branch", PLACE), coach: joined(GymUser, row, "coach", PERSON))
      end

      def booking(row)
        with(Booking.instantiate(row.slice(*BOOKING)), switched_to: switched_to(row), child: joined(ClientChild, row, "child", CHILD),
             client: Client.instantiate("id" => row["client_id"], "full_name" => row["client_full_name"]),
             replacement_requests: [ joined(SessionReplacementRequest, row, "request", REQUEST) ].compact)
      end

      def switched_to(row)
        return unless row["switched_id"]

        slot = with(joined(SessionSlot, row, "new", NEW_SESSION), branch: joined(Branch, row, "new_place", PLACE), coach: joined(GymUser, row, "new_coach", PERSON))
        with(Booking.instantiate("id" => row["switched_id"], "slot_id" => slot.id, "switched_from" => row["id"]), slot: slot)
      end

      # The model of a joined table, or nil when there was no such row.
      def joined(model, row, prefix, names)
        model.instantiate(names.to_h { [ _1, row["#{prefix}_#{_1}"] ] }) if row["#{prefix}_id"]
      end

      # The record with these associations loaded, so reading them asks the database nothing.
      def with(record, **associations)
        associations.each { |name, value| record.association(name).target = value }
        record
      end
    end
  end
end
