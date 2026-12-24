# Query shape: four queries of plain rows, approved by the project owner 2026-12-20: the people, the sessions, the weekly times
# and the branches. Reading every coming session of the coach, as their own save does, was slower for a busy one. Sports table: D1
# join approved 2026-12-21; the added coach_sports/provider_sports/sports subqueries in the people query (each person's sport ids
# and the place's, so that ProviderApp::AcademyService needs no query; and every sport's key by id, `sports` read whole, so that
# the form's key becomes an id with no query; still four queries): approved 2026-12-22
# (docs/superpowers/specs/sports-table/step1-unapproved-numbers.md, item 2).
# Query shape: one start per time (S-Q3, plan 2026-12-24-sessions-at-once-sets.md): one more query, SAME_START_SQL, only when a
# time is added or moved to another branch, weekday or start; the branch's weekly times through
# availability_rules_provider_branch_idx (provider_id, branch_id). Approved 2026-12-24.
module Admin
  # What changing one weekly time needs, as ProviderApp::WeeklyTimesDto reads it: its own sessions, its coach's weekly times at
  # every branch, and, when a group is offered, the sessions its coach is booked for (only those can be in a group's way).
  class WeeklyTimeContext < ApplicationContext
    Week = ProviderApp::WeeklyTimesContext

    # The owner, and the coach when that is somebody else, with their sport ids and the place's, in the sports' position order.
    PEOPLE_SQL = <<~SQL.freeze
      SELECT m.*, EXISTS (SELECT 1 FROM coach_branches c WHERE c.gym_user_id = m.id AND c.branch_id = CAST(:branch_id AS uuid)) AS assigned,
             (SELECT COALESCE(jsonb_agg(cs.sport_id ORDER BY sp.position), '[]') FROM coach_sports cs JOIN sports sp ON sp.id = cs.sport_id
               WHERE cs.gym_user_id = m.id) AS sport_ids,
             (SELECT COALESCE(jsonb_agg(ps.sport_id ORDER BY sp.position), '[]') FROM provider_sports ps JOIN sports sp ON sp.id = ps.sport_id
               WHERE ps.provider_id = :provider_id) AS place_sport_ids,
             (SELECT COALESCE(jsonb_object_agg(sp.id, sp.key), '{}'::jsonb) FROM sports sp) AS sport_keys
      FROM gym_users m WHERE m.provider_id = :provider_id AND (m.is_owner OR m.id = CAST(:coach_id AS uuid))
    SQL

    BOOKINGS = <<~SQL.freeze
      CROSS JOIN LATERAL (
        SELECT count(*) > 0 AS any_booking, COALESCE(bool_or(status = 'booked'), false) AS booked,
               COALESCE(bool_or(status IN ('booked', 'pending_payment')), false) AS held
        FROM bookings WHERE slot_id = s.id
      ) b
    SQL

    # The owner is their own id, and at a private coach no coach at all too (A4, 2026-12-23: at an academy no coach is nobody's).
    def self.of_coach(row)
      "(#{row}.coach_id = CAST(:coach_id AS uuid) OR (:is_owner AND (#{row}.coach_id = CAST(:owner_id AS uuid) OR (:null_is_owner AND #{row}.coach_id IS NULL))))"
    end
    private_class_method :of_coach

    # Sessions in ANY status: a cancelled one, or one moved away from a coming date (rule_starts_at), keeps its date taken.
    OWN_SESSIONS_SQL = <<~SQL.freeze
      SELECT s.*, s.xmin::text AS row_version, b.* FROM session_slots s #{BOOKINGS}
      WHERE s.provider_id = :provider_id AND s.rule_id = CAST(:time_id AS uuid) AND (s.starts_at >= :now OR s.rule_starts_at >= :now)
    SQL

    # Branch by branch, through the index of open sessions (provider, branch, start). `<> 'cancelled'` is that index's own condition.
    BOOKED_SESSIONS_SQL = <<~SQL.freeze
      SELECT s.*, b.* FROM (SELECT id FROM branches WHERE provider_id = :provider_id OFFSET 0) br
      CROSS JOIN LATERAL (
        SELECT x.*, x.xmin::text AS row_version FROM session_slots x
        WHERE x.provider_id = :provider_id AND x.branch_id = br.id AND x.status = 'open' AND x.status <> 'cancelled' AND x.starts_at >= :now
          AND (x.rule_id IS NULL OR x.rule_id IS DISTINCT FROM CAST(:time_id AS uuid)) AND #{of_coach("x")}
        OFFSET 0
      ) s #{BOOKINGS}
      WHERE s.booked_count > 0 OR b.held
    SQL

    TIMES_SQL = <<~SQL.freeze
      SELECT r.*, r.xmin::text AS row_version FROM availability_rules r
      WHERE r.provider_id = :provider_id AND ((:coach_times AND #{of_coach("r")}) OR r.id = ANY (CAST(:time_ids AS uuid[])))
    SQL

    # The weekly times at the branch, weekday and start the time is saved at (S-Q3: the same start only).
    SAME_START_SQL = <<~SQL.freeze
      SELECT r.*, r.xmin::text AS row_version FROM availability_rules r
      WHERE r.provider_id = :provider_id AND r.branch_id = CAST(:branch_id AS uuid) AND r.weekday = :weekday AND r.start_time = CAST(:start_time AS time)
    SQL

    BRANCHES_SQL = "SELECT * FROM branches WHERE provider_id = :provider_id AND id = ANY (CAST(:branch_ids AS uuid[]))".freeze

    class << self
      # `time_id`: the one being changed, nil for a new one. `offers_group`: whether it is a group clients can book afterwards.
      # `coach_times`: the coach's other weekly times, for a group and for the warning; stopping or removing one doesn't need them.
      # `academy`, `no_coach`: as ProviderApp::WeeklyTimesContext.load (A4). With no coach nothing else is the time's coach's.
      # Sets: `set_with`, the other sessions of the set the time is added to or belongs to (looked up by id, as the time itself).
      # `start`: [weekday, minutes of the day] the time is added or moved to, for the branch's weekly times there; nil reads none.
      def load(provider_id:, coach_id:, branch_id:, time_id:, offers_group:, now:, coach_times: true, academy: false, no_coach: false, set_with: [], start: nil)
        people = rows(PEOPLE_SQL, provider_id: provider_id, coach_id: uuid(coach_id), branch_id: uuid(branch_id))
        owner_id = people.find { _1["is_owner"] }&.fetch("id")
        asked = { provider_id: provider_id, coach_id: uuid(coach_id), owner_id: owner_id, is_owner: !no_coach && (coach_id.nil? || coach_id == owner_id), time_id: uuid(time_id),
                  now: now, null_is_owner: !academy }

        sessions = sessions(asked, offers_group)
        times = rows(TIMES_SQL, **asked, coach_times: coach_times, time_ids: uuid_list([ time_id, *set_with, *sessions.pluck("rule_id") ]))
        branches = rows(BRANCHES_SQL, provider_id: provider_id, branch_ids: uuid_list([ branch_id, *times.pluck("branch_id") ]))
        loaded(people, sessions, times, branches, now: now, branch_id: branch_id, coach_id: coach_id, no_coach: no_coach)
          .with(same_start: same_start(provider_id, branch_id, start))
      end

      private

      def same_start(provider_id, branch_id, start)
        return [] unless start && uuid(branch_id)

        weekday, from = start
        found = rows(SAME_START_SQL, provider_id: provider_id, branch_id: uuid(branch_id), weekday: weekday, start_time: format("%02d:%02d", from / 60, from % 60))
        models(AvailabilityRule, found.map { _1.except("row_version") }).zip(found.pluck("row_version"))
      end

      def sessions(asked, offers_group)
        parts = [ (OWN_SESSIONS_SQL if asked[:time_id]), (BOOKED_SESSIONS_SQL if offers_group) ].compact
        parts.empty? ? [] : rows(parts.join(" UNION ALL "), **asked)
      end

      def loaded(people, sessions, times, branches, **asked)
        Week::Loaded.new(
          **asked, roles: [],
          branches: branches.map { Branch.instantiate(_1) }, members: people.map { GymUser.instantiate(_1.except("assigned", "password_hash", "sport_ids", "place_sport_ids", "sport_keys")) },
          coach_sports: people.to_h { [ _1["id"], JSON.parse(_1["sport_ids"]) ] }, place_sports: people.first ? JSON.parse(people.first["place_sport_ids"]) : [],
          sport_keys: people.first ? JSON.parse(people.first["sport_keys"]) : {},
          assigned_ids: people.select { _1["assigned"] }.pluck("id"),
          versions: (times + sessions).to_h { [ _1["id"], _1["row_version"] ] },
          bookings: sessions.to_h { [ _1["id"], Week::Bookings.new(any: _1["any_booking"], booked: _1["booked"], held: _1["held"]) ] },
          times: times.map { AvailabilityRule.instantiate(_1.except("row_version")) },
          sessions: sessions.map { SessionSlot.instantiate(_1.except("row_version", "any_booking", "booked", "held")) }
        )
      end
    end
  end
end
