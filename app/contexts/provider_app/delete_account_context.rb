# Query shape: one query with CTEs. Locks: none, the save's own conditions guard it. Approved by the project owner
# 2026-12-18 (docs/superpowers/specs/delete-account/context-options.md). Also read for the deletion date (DeletionDateService), with
# the ends of sessions and packages: approved 2026-12-21. Sports table: D1 join approved 2026-12-21; the
# added coach_sports/provider_sports subqueries (each coaching member's sport ids and the place's, in the same one query):
# approved 2026-12-22 (docs/superpowers/specs/sports-table/step1-unapproved-numbers.md, item 2).
# Each booked session's branch looked up by id (LATERAL), not joined: 4.4 → 2.9 ms on 6,000 branches, the same rows. Approved
# 2026-12-22 (docs/superpowers/plans/2026-12-22-step-14-part-2.md, D3).
module ProviderApp
  # What deleting a coach's account needs: the person and their place, who goes with them (the whole academy for an owner
  # or a private coach), their coming sessions and whether a client holds a seat, the place's weekly times, the packages
  # clients still use, the clients booked in what a closing place cancels, and the files to delete.
  class DeleteAccountContext < ApplicationContext
    # `versions`: id => the row's version (xmin) when it was read, for every row the save may change. `place_sports`: the place's
    # sport ids (provider_sports).
    Loaded = Data.define(:now, :user, :provider, :members, :coaching, :sessions, :seats, :rules, :packages, :catalog, :sport_files, :documents, :versions,
                         :place_sports)

    SQL = <<~SQL.freeze
      WITH me AS MATERIALIZED (
        SELECT u.*, u.xmin::text AS row_version FROM gym_users u WHERE u.id = :user_id
      ),
      place AS MATERIALIZED (
        SELECT p.*, p.xmin::text AS row_version FROM providers p WHERE p.id = (SELECT provider_id FROM me)
      ),
      members AS MATERIALIZED (
        SELECT m.*, m.xmin::text AS row_version FROM gym_users m, me
        -- An owner takes everyone not deleted yet, coaches they had removed too; a coach only themselves.
        WHERE m.provider_id = me.provider_id AND m.deleted_at IS NULL AND (me.is_owner OR m.id = me.id)
      ),
      ahead AS MATERIALIZED (
        SELECT s.id, s.coach_id, s.rule_id, s.branch_id, s.kind, s.starts_at, s.ends_at, s.booked_count, s.xmin::text AS row_version,
               b.held, b.any_booking
        FROM me, session_slots s
        CROSS JOIN LATERAL (
          SELECT COALESCE(bool_or(status IN ('booked', 'pending_payment')), false) AS held, count(*) > 0 AS any_booking FROM bookings WHERE slot_id = s.id
        ) b
        WHERE s.provider_id = me.provider_id AND s.status = 'open' AND s.starts_at > :now AND (me.is_owner OR s.coach_id = me.id)
      ),
      -- Who is booked in them, only when the place closes: their sessions are cancelled and they are told.
      seats AS MATERIALIZED (
        SELECT b.client_id, b.subscription_id, a.id AS slot_id, c.full_name AS client_name, c.email, br.name AS branch_name
        FROM me, ahead a JOIN bookings b ON b.slot_id = a.id AND b.status = 'booked'
        JOIN clients c ON c.id = b.client_id
        -- Each session's branch by id: joined, Postgres read every branch (step 14 part 2, D3).
        CROSS JOIN LATERAL (SELECT br.name FROM branches br WHERE br.id = a.branch_id OFFSET 0) br
        WHERE me.is_owner
      ),
      -- With sessions left, or (the place closing) with a session ahead that is cancelled: a package all booked, a single session.
      packages AS MATERIALIZED (
        SELECT s.id, s.client_id, s.sport_id, s.ends_at, s.xmin::text AS row_version, pay.id AS payment_id, pay.xmin::text AS payment_version,
               gs.id AS share_id, gs.version AS share_version,
               (s.status = 'active' AND s.provider_package_id IS NOT NULL AND s.ends_at > :now AND s.sessions_used < s.sessions_total) AS sessions_left
        FROM me, subscriptions s
        LEFT JOIN payments pay ON pay.subscription_id = s.id AND pay.purpose = 'subscription' AND pay.status = 'paid' AND pay.refund_needed_at IS NULL
                               AND NOT EXISTS (SELECT 1 FROM payment_refunds r WHERE r.payment_id = pay.id)
        -- Paid by a group payment (Node migration 0135): the person's share of it, by group_purchase_people_subscription_idx.
        LEFT JOIN LATERAL (
          SELECT gp.id, gp.xmin::text AS version FROM group_purchase_people gp
          WHERE gp.subscription_id = s.id AND pay.id IS NULL AND gp.payer = 'buyer' AND gp.refund_needed_at IS NULL
            AND EXISTS (SELECT 1 FROM payments gpay WHERE gpay.group_purchase_id = gp.group_purchase_id AND gpay.purpose = 'group' AND gpay.status = 'paid' OFFSET 0)
          OFFSET 0
        ) gs ON true
        WHERE s.provider_id = me.provider_id AND s.partner_type = 'training'
          AND ((s.status = 'active' AND s.provider_package_id IS NOT NULL AND s.ends_at > :now AND s.sessions_used < s.sessions_total)
               OR (s.status IN ('active', 'ended') AND s.id IN (SELECT subscription_id FROM seats)))
      )
      SELECT
        COALESCE((SELECT to_jsonb(me) FROM me), 'null') AS person,
        COALESCE((SELECT to_jsonb(place) FROM place), 'null') AS provider,
        (SELECT COALESCE(jsonb_agg(to_jsonb(m) - 'password_hash'), '[]') FROM members m) AS members,
        (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', c.id, 'is_owner', c.is_owner,
                                                      'sport_ids', (SELECT COALESCE(jsonb_agg(cs.sport_id), '[]') FROM coach_sports cs WHERE cs.gym_user_id = c.id))), '[]')
          FROM gym_users c, me WHERE c.provider_id = me.provider_id AND c.status <> 'removed' AND c.coaches) AS coaching,
        (SELECT COALESCE(jsonb_agg(ps.sport_id), '[]') FROM provider_sports ps, me WHERE ps.provider_id = me.provider_id) AS place_sports,
        (SELECT COALESCE(jsonb_agg(to_jsonb(a)), '[]') FROM ahead a) AS sessions,
        (SELECT COALESCE(jsonb_agg(to_jsonb(t)), '[]') FROM seats t) AS seats,
        (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', r.id, 'coach_id', r.coach_id, 'published', r.published, 'sport_id', r.sport_id, 'row_version', r.xmin::text)), '[]')
          FROM availability_rules r, me WHERE r.provider_id = me.provider_id) AS rules,
        (SELECT COALESCE(jsonb_agg(to_jsonb(k)), '[]') FROM packages k) AS packages,
        (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', c.id, 'sport_id', c.sport_id, 'row_version', c.xmin::text)), '[]')
          FROM provider_packages c, me WHERE c.provider_id = me.provider_id AND c.archived_at IS NULL AND c.session_count IS NOT NULL) AS catalog,
        (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', f.id, 'file_key', f.file_key)), '[]')
          FROM sport_document_files f, me WHERE f.provider_id = me.provider_id AND (me.is_owner OR f.gym_user_id = me.id)) AS sport_files,
        (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', d.id, 'file_path', d.file_path)), '[]')
          FROM documents d, me WHERE me.is_owner AND d.provider_id = me.provider_id) AS documents
    SQL

    class << self
      def load(user_id:, now:)
        found = row(SQL, user_id: uuid(user_id), now: now)
        return nil if found["person"].nil?

        user, provider, members = found.values_at("person", "provider", "members")
        packages, rules, catalog, sessions = found.values_at("packages", "rules", "catalog", "sessions")
        Loaded.new(
          now: now,
          user: models(GymUser, [ user.except("row_version") ]).first,
          provider: models(Provider, [ provider.except("row_version") ]).first,
          members: models(GymUser, members.map { _1.except("row_version") }),
          coaching: found["coaching"], place_sports: found["place_sports"], sessions: sessions.map { _1.except("row_version") }, seats: found["seats"],
          rules: rules.map { _1.except("row_version") },
          packages: packages.map { _1.except("row_version", "payment_version", "share_version") },
          catalog: catalog.map { _1.except("row_version") },
          sport_files: found["sport_files"], documents: found["documents"],
          versions: versions(packages, [ user, provider, *members, *rules, *catalog, *packages, *sessions ])
        )
      end

      private

      def versions(packages, rows)
        payments = packages.filter_map { [ _1["payment_id"], _1["payment_version"] ] if _1["payment_id"] }
        shares = packages.filter_map { [ _1["share_id"], _1["share_version"] ] if _1["share_id"] }
        rows.to_h { [ _1["id"], _1["row_version"] ] }.merge(payments.to_h).merge(shares.to_h)
      end
    end
  end
end
