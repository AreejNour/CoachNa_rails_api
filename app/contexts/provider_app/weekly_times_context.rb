# Query shape: one query with CTEs, chosen by the project owner 2026-12-17. The coach's weekly times are few and used twice,
# and everything comes from one moment. Approved 2026-12-20: the weekly time of a session is looked up by its id (LATERAL ...
# OFFSET 0), because a join on many sessions read every weekly time of every place. Sports table: D1 join approved 2026-12-21; the
# added coach_sports/provider_sports/sports subqueries (the coach's and owner's sport ids, the place's, and every sport's key by id,
# so that AcademyService, turning the request's keys into ids and the answer need no query): approved 2026-12-22
# (docs/superpowers/specs/sports-table/step1-unapproved-numbers.md, item 2).
module ProviderApp
  # What saving a coach's weekly times needs: the branch, the coach and the owner, the coach's weekly times at every branch,
  # and their coming sessions with what their bookings say. The owner is both their own id and no coach at all.
  class WeeklyTimesContext < ApplicationContext
    Bookings = Data.define(:any, :booked, :held)
    # `versions`: id => the row's version (xmin) when it was read, for weekly times and sessions. `coach_sports`: member id => their
    # sport ids (coach_sports); `place_sports`: the place's (provider_sports). Both in the sports' position order. `sport_keys`:
    # sport id => key.
    Loaded = Data.define(:now, :branch_id, :coach_id, :branches, :members, :assigned_ids, :roles, :times, :sessions, :bookings, :versions, :coach_sports, :place_sports,
                         :sport_keys)

    # Sessions in ANY status: a cancelled one, or one moved away from a coming date (rule_starts_at), keeps its date taken.
    SQL = <<~SQL.freeze
      WITH owner AS MATERIALIZED (SELECT id FROM gym_users WHERE provider_id = :provider_id AND is_owner LIMIT 1),
      who AS MATERIALIZED (
        SELECT CAST(:coach_id AS uuid) AS coach_id, (SELECT id FROM owner) AS owner_id,
               CAST(:coach_id AS uuid) IS NULL OR CAST(:coach_id AS uuid) = (SELECT id FROM owner) AS is_owner
      ),
      my_times AS MATERIALIZED (
        SELECT r.*, r.xmin::text AS row_version FROM availability_rules r, who
        WHERE r.provider_id = :provider_id
          AND (r.coach_id = who.coach_id OR (who.is_owner AND (r.coach_id IS NULL OR r.coach_id = who.owner_id)) OR r.id = ANY (CAST(:time_ids AS uuid[])))
      ),
      my_sessions AS MATERIALIZED (
        SELECT s.*, s.xmin::text AS row_version, b.any_booking, b.booked, b.held FROM who, session_slots s
        CROSS JOIN LATERAL (
          SELECT count(*) > 0 AS any_booking, COALESCE(bool_or(status = 'booked'), false) AS booked,
                 COALESCE(bool_or(status IN ('booked', 'pending_payment')), false) AS held
          FROM bookings WHERE slot_id = s.id
        ) b
        WHERE s.provider_id = :provider_id AND (s.starts_at >= :now OR s.rule_starts_at >= :now)
          AND (s.rule_id IN (SELECT id FROM my_times) OR s.coach_id = who.coach_id OR (who.is_owner AND (s.coach_id IS NULL OR s.coach_id = who.owner_id)))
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

    class << self
      def load(provider_id:, user_id:, coach_id:, branch_id:, time_ids:, now:)
        found = row(SQL, provider_id: provider_id, user_id: uuid(user_id), coach_id: uuid(coach_id), branch_id: uuid(branch_id), time_ids: uuid_list(time_ids), now: now)
        times, sessions = found.values_at("times", "sessions")
        Loaded.new(
          now: now, branch_id: branch_id, coach_id: coach_id,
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
