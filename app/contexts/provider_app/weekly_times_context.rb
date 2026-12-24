# Query shape: one query with CTEs, chosen by the project owner 2026-12-17. The coach's weekly times are few and used twice,
# and everything comes from one moment. Approved 2026-12-20: the weekly time of a session is looked up by its id (LATERAL ...
# OFFSET 0), because a join on many sessions read every weekly time of every place. Sports table: D1 join approved 2026-12-21; the
# added coach_sports/provider_sports/sports subqueries (the coach's and owner's sport ids, the place's, and every sport's key by id,
# so that AcademyService, turning the request's keys into ids and the answer need no query): approved 2026-12-22
# (docs/superpowers/specs/sports-table/step1-unapproved-numbers.md, item 2).
# A4 (approved 2026-12-23): at an academy a time with no coach is nobody's (the academy chooses), so only a private coach's
# rows with no coach are the owner's (:null_is_owner); per branch (:no_coach) the times with no coach at the branch are loaded,
# with only their own sessions. The academy-wide save reads with ACADEMY_SQL below (read shape C).
# Sets (docs/superpowers/plans/2026-12-24-sessions-at-once-sets.md, S-Q2 decided by the owner 2026-12-24): the save's "same start"
# check is one more read (SETS_SQL), before the one above; no availability_rules_set_idx.
module ProviderApp
  # What saving a coach's weekly times needs: the branch, the coach and the owner, the coach's weekly times at every branch,
  # and their coming sessions with what their bookings say. The owner is both their own id and no coach at all.
  class WeeklyTimesContext < ApplicationContext
    Bookings = Data.define(:any, :booked, :held)
    # `versions`: id => the row's version (xmin) when it was read, for weekly times and sessions. `coach_sports`: member id => their
    # sport ids (coach_sports); `place_sports`: the place's (provider_sports). Both in the sports' position order. `sport_keys`:
    # sport id => key.
    # `no_coach`: A4, the times saved have no coach (per branch or per academy). `active_branch_ids`: per academy, the active
    # branches the timetable is copied to, in id order (nil otherwise).
    # Sets: `same_start`, the branch's weekly times at the starts being saved, and every row of the sets the save names (each
    # with `in_set` true, and its version); `set_keys`, [branch id, set id] of those whole sets (`:all` per academy, where every
    # copy is loaded); `coaches`, coach id => { "takes" => coach_takes_clients at the time's sport, "here" => works at the branch }.
    Loaded = Data.define(:now, :branch_id, :coach_id, :no_coach, :active_branch_ids, :branches, :members, :assigned_ids, :roles, :times, :sessions, :bookings, :versions, :coach_sports, :place_sports,
                         :sport_keys, :same_start, :set_keys, :coaches) do
      def initialize(no_coach: false, active_branch_ids: nil, same_start: [], set_keys: [], coaches: {}, **) = super
    end

    # Sets, the save's one more read (S-Q2, approved 2026-12-24). Each part is looked up by keys: a named row by its id (pkey), a
    # set by its branch's weekly times (availability_rules_provider_branch_idx, then set_id), a start by the branch's weekly times
    # at that weekday and start. And each coach put on a time: whether they may take clients at the time's sport (a sport not
    # sent: the place's only one), and whether they work at the branch.
    SETS_SQL = <<~SQL.freeze
      WITH named AS MATERIALIZED (
        SELECT n.branch_id, n.set_id FROM availability_rules n
        WHERE n.id = ANY (CAST(:time_ids AS uuid[])) AND n.provider_id = :provider_id AND n.set_id IS NOT NULL
        UNION
        SELECT CAST(:branch_id AS uuid), s FROM unnest(CAST(:set_ids AS uuid[])) s WHERE CAST(:branch_id AS uuid) IS NOT NULL
      ),
      found AS MATERIALIZED (
        SELECT r.*, true AS in_set FROM named n
        CROSS JOIN LATERAL (
          SELECT x.*, x.xmin::text AS row_version FROM availability_rules x
          WHERE x.provider_id = :provider_id AND x.branch_id = n.branch_id AND x.set_id = n.set_id OFFSET 0
        ) r
        UNION ALL
        SELECT r.*, false FROM jsonb_to_recordset(CAST(:starts AS jsonb)) a(weekday int, start_time time)
        CROSS JOIN LATERAL (
          SELECT x.*, x.xmin::text AS row_version FROM availability_rules x
          WHERE x.provider_id = :provider_id AND x.branch_id = CAST(:branch_id AS uuid) AND x.weekday = a.weekday AND x.start_time = a.start_time OFFSET 0
        ) r
      )
      SELECT
        (SELECT COALESCE(jsonb_agg(to_jsonb(f)), '[]') FROM found f) AS rules,
        (SELECT COALESCE(jsonb_object_agg(m.id || ':' || COALESCE(c.sport, ''), jsonb_build_object(
                  'takes', coach_takes_clients(:provider_id, m.id, COALESCE(
                             (SELECT sp.id FROM sports sp WHERE sp.key = c.sport),
                             (SELECT CASE WHEN count(*) = 1 THEN min(ps.sport_id::text)::uuid END FROM provider_sports ps WHERE ps.provider_id = :provider_id))),
                  'here', EXISTS (SELECT 1 FROM coach_branches cb WHERE cb.gym_user_id = m.id AND cb.branch_id = CAST(:branch_id AS uuid)))), '{}')
          FROM jsonb_to_recordset(CAST(:coaches AS jsonb)) c(id uuid, sport text)
          JOIN gym_users m ON m.id = c.id AND m.provider_id = :provider_id) AS coaches
    SQL

    # Sessions in ANY status: a cancelled one, or one moved away from a coming date (rule_starts_at), keeps its date taken.
    SQL = <<~SQL.freeze
      WITH owner AS MATERIALIZED (SELECT id FROM gym_users WHERE provider_id = :provider_id AND is_owner LIMIT 1),
      who AS MATERIALIZED (
        SELECT CAST(:coach_id AS uuid) AS coach_id, (SELECT id FROM owner) AS owner_id,
               NOT :no_coach AND (CAST(:coach_id AS uuid) IS NULL OR CAST(:coach_id AS uuid) = (SELECT id FROM owner)) AS is_owner
      ),
      my_times AS MATERIALIZED (
        SELECT r.*, r.xmin::text AS row_version FROM availability_rules r, who
        WHERE r.provider_id = :provider_id
          AND (r.coach_id = who.coach_id OR (who.is_owner AND (r.coach_id = who.owner_id OR (:null_is_owner AND r.coach_id IS NULL)))
               OR (:no_coach AND r.coach_id IS NULL AND r.branch_id = :branch_id) OR r.id = ANY (CAST(:time_ids AS uuid[])))
      ),
      my_sessions AS MATERIALIZED (
        SELECT s.*, s.xmin::text AS row_version, b.any_booking, b.booked, b.held FROM who, session_slots s
        CROSS JOIN LATERAL (
          SELECT count(*) > 0 AS any_booking, COALESCE(bool_or(status = 'booked'), false) AS booked,
                 COALESCE(bool_or(status IN ('booked', 'pending_payment')), false) AS held
          FROM bookings WHERE slot_id = s.id
        ) b
        WHERE s.provider_id = :provider_id AND (s.starts_at >= :now OR s.rule_starts_at >= :now)
          AND (s.rule_id IN (SELECT id FROM my_times) OR s.coach_id = who.coach_id OR (who.is_owner AND (s.coach_id = who.owner_id OR (:null_is_owner AND s.coach_id IS NULL))))
      )
      SELECT
        (SELECT COALESCE(jsonb_agg(to_jsonb(b)), '[]') FROM branches b
          WHERE b.provider_id = :provider_id AND (b.id = :branch_id OR b.id IN (SELECT branch_id FROM my_times))) AS branches,
        (SELECT COALESCE(jsonb_agg(to_jsonb(m) - 'password_hash'), '[]') FROM gym_users m
          WHERE m.provider_id = :provider_id AND m.id IN (SELECT coach_id FROM who UNION SELECT owner_id FROM who)) AS members,
        (SELECT COALESCE(jsonb_object_agg(m.id, (SELECT COALESCE(jsonb_agg(cs.sport_id ORDER BY sp.position), '[]')
                                                 FROM coach_sports cs JOIN sports sp ON sp.id = cs.sport_id WHERE cs.gym_user_id = m.id)), '{}')
          FROM gym_users m WHERE m.provider_id = :provider_id AND m.id IN (SELECT coach_id FROM who UNION SELECT owner_id FROM who)) AS coach_sports,
        (SELECT COALESCE(jsonb_agg(ps.sport_id ORDER BY sp.position), '[]') FROM provider_sports ps JOIN sports sp ON sp.id = ps.sport_id
          WHERE ps.provider_id = :provider_id) AS place_sports,
        (SELECT COALESCE(jsonb_object_agg(sp.id, sp.key), '{}'::jsonb) FROM sports sp) AS sport_keys,
        (SELECT COALESCE(jsonb_agg(gym_user_id), '[]') FROM coach_branches
          WHERE branch_id = :branch_id AND gym_user_id IN (SELECT coach_id FROM who UNION SELECT owner_id FROM who)) AS assigned_ids,
        (SELECT COALESCE(jsonb_agg(jsonb_build_object('branch_id', u.branch_id, 'permissions', r.permissions)), '[]')
          FROM user_branch_roles u JOIN roles r ON r.id = u.role_id WHERE u.gym_user_id = :user_id) AS roles,
        (SELECT COALESCE(jsonb_agg(to_jsonb(t)), '[]') FROM (
          SELECT * FROM my_times
          UNION ALL
          SELECT r.* FROM (SELECT DISTINCT rule_id FROM my_sessions WHERE rule_id IS NOT NULL) u
          CROSS JOIN LATERAL (SELECT a.*, a.xmin::text AS row_version FROM availability_rules a WHERE a.id = u.rule_id OFFSET 0) r
          WHERE r.id NOT IN (SELECT id FROM my_times)) t) AS times,
        (SELECT COALESCE(jsonb_agg(to_jsonb(s)), '[]') FROM my_sessions s) AS sessions
    SQL

    # A4, the academy-wide save (read shape C, approved by the owner 2026-12-23): every copy of the academy's timetable (few: a
    # provider's weekly times, by availability_rules_provider_branch_idx; no timetable_id index, the owner's decision), but only the
    # sessions of the times being saved, each copy's looked up by its id (index_session_slots_on_rule_id_starts_at): a time with no
    # coach clashes with nobody, so no other time's sessions are needed. `whole_week`: the private week is sent, so every private
    # copy is being saved. Also the academy's branches (the open ones are what the timetable is copied to), the owner, the
    # place's sports and the user's roles.
    ACADEMY_SQL = <<~SQL.freeze
      WITH copies AS MATERIALIZED (
        SELECT r.*, r.xmin::text AS row_version FROM availability_rules r WHERE r.provider_id = :provider_id AND r.timetable_id IS NOT NULL
      ),
      saved AS MATERIALIZED (
        SELECT c.id FROM copies c
        WHERE c.timetable_id IN (SELECT timetable_id FROM copies WHERE id = ANY (CAST(:time_ids AS uuid[])) OR timetable_id = ANY (CAST(:time_ids AS uuid[])))
           OR (:whole_week AND c.kind = 'private') OR c.branch_id = CAST(:branch_id AS uuid)
      ),
      my_sessions AS MATERIALIZED (
        SELECT s.*, b.any_booking, b.booked, b.held FROM saved t
        CROSS JOIN LATERAL (
          SELECT x.*, x.xmin::text AS row_version FROM session_slots x
          WHERE x.rule_id = t.id AND (x.starts_at >= :now OR x.rule_starts_at >= :now) OFFSET 0
        ) s
        CROSS JOIN LATERAL (
          SELECT count(*) > 0 AS any_booking, COALESCE(bool_or(status = 'booked'), false) AS booked,
                 COALESCE(bool_or(status IN ('booked', 'pending_payment')), false) AS held
          FROM bookings WHERE slot_id = s.id
        ) b
      )
      SELECT
        (SELECT COALESCE(jsonb_agg(to_jsonb(b) ORDER BY b.id), '[]') FROM branches b WHERE b.provider_id = :provider_id) AS branches,
        (SELECT COALESCE(jsonb_agg(to_jsonb(m) - 'password_hash'), '[]') FROM gym_users m WHERE m.provider_id = :provider_id AND m.is_owner) AS members,
        (SELECT COALESCE(jsonb_agg(ps.sport_id ORDER BY sp.position), '[]') FROM provider_sports ps JOIN sports sp ON sp.id = ps.sport_id
          WHERE ps.provider_id = :provider_id) AS place_sports,
        (SELECT COALESCE(jsonb_object_agg(sp.id, sp.key), '{}'::jsonb) FROM sports sp) AS sport_keys,
        (SELECT COALESCE(jsonb_agg(jsonb_build_object('branch_id', u.branch_id, 'permissions', r.permissions)), '[]')
          FROM user_branch_roles u JOIN roles r ON r.id = u.role_id WHERE u.gym_user_id = :user_id) AS roles,
        (SELECT COALESCE(jsonb_agg(to_jsonb(c)), '[]') FROM copies c) AS times,
        (SELECT COALESCE(jsonb_agg(to_jsonb(s)), '[]') FROM my_sessions s) AS sessions
    SQL

    class << self
      # A4: what saving the academy-wide timetable needs (ACADEMY_SQL). `time_ids`: the copies (or timetable ids) asked for.
      # `branch_id`: also every copy at that branch is being saved (a branch opened again, FillBranchTimetableOrchestrator).
      # Sets: `coaches`, the coaches put on times ([[id, sport key]]): per academy only they are read more (SETS_SQL), as every copy
      # of every set is loaded already.
      def load_academy(provider_id:, user_id:, time_ids:, whole_week:, now:, branch_id: nil, coaches: [])
        found = row(ACADEMY_SQL, provider_id: provider_id, user_id: uuid(user_id), time_ids: uuid_list(time_ids), whole_week: whole_week, now: now, branch_id: uuid(branch_id))
        active = found["branches"].select { _1["status"] == "active" }.map { _1["id"] }
        checked = coaches.any? ? sets(provider_id: provider_id, branch_id: nil, time_ids: [], set_ids: [], starts: [], coaches: coaches)["coaches"] : {}
        loaded(found.merge("assigned_ids" => [], "coach_sports" => {}), now: now, branch_id: active.first, coach_id: nil, no_coach: true, active_branch_ids: active)
          .with(set_keys: :all, coaches: checked)
      end

      # `academy`: the place is an academy (A4: there a time with no coach is nobody's). `no_coach`: the times saved have none.
      # Sets: `sets`, read SETS_SQL first (the save of times: `starts` [[weekday, "HH:MM"]], `set_ids`, `coaches`); the rows of
      # the sets it finds are then loaded as the save's own, with their sessions.
      def load(provider_id:, user_id:, coach_id:, branch_id:, time_ids:, now:, academy: false, no_coach: false, sets: nil)
        extra = sets ? sets(provider_id: provider_id, branch_id: branch_id, time_ids: time_ids, **sets) : nil
        in_sets = extra ? extra["rules"].select { _1["in_set"] }.map { _1["id"] } : []
        found = row(SQL, provider_id: provider_id, user_id: uuid(user_id), coach_id: uuid(coach_id), branch_id: uuid(branch_id), time_ids: uuid_list((time_ids + in_sets).uniq), now: now,
                         null_is_owner: !academy, no_coach: no_coach)
        result = loaded(found, now: now, branch_id: branch_id, coach_id: coach_id, no_coach: no_coach)
        return result unless extra

        rules = extra["rules"].uniq { _1["id"] }
        result.with(same_start: models(AvailabilityRule, rules.map { _1.except("row_version", "in_set") }).zip(rules.map { _1["row_version"] }),
                    set_keys: extra["rules"].select { _1["in_set"] }.map { [ _1["branch_id"], _1["set_id"] ] }.uniq, coaches: extra["coaches"])
      end

      private

      def sets(provider_id:, branch_id:, time_ids:, set_ids:, starts:, coaches:)
        row(SETS_SQL, provider_id: provider_id, branch_id: uuid(branch_id), time_ids: uuid_list(time_ids), set_ids: uuid_list(set_ids),
                      starts: starts.map { |weekday, start| { weekday: weekday, start_time: start } }.to_json,
                      coaches: coaches.map { |id, sport| { id: id, sport: sport } }.to_json)
      end

      def loaded(found, now:, branch_id:, coach_id:, no_coach:, active_branch_ids: nil)
        times, sessions = found.values_at("times", "sessions")
        Loaded.new(
          now: now, branch_id: branch_id, coach_id: coach_id, no_coach: no_coach, active_branch_ids: active_branch_ids,
          branches: models(Branch, found["branches"]), members: models(GymUser, found["members"]),
          assigned_ids: found["assigned_ids"], roles: found["roles"], coach_sports: found["coach_sports"], place_sports: found["place_sports"],
          sport_keys: found["sport_keys"] || {},
          versions: (times + sessions).to_h { [ _1["id"], _1["row_version"] ] },
          bookings: sessions.to_h { [ _1["id"], Bookings.new(any: _1["any_booking"], booked: _1["booked"], held: _1["held"]) ] },
          times: models(AvailabilityRule, times.map { _1.except("row_version") }),
          sessions: models(SessionSlot, sessions.map { _1.except("row_version", "any_booking", "booked", "held") })
        )
      end
    end
  end
end
