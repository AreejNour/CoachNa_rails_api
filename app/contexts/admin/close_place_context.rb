# Query shape: one query with CTEs, the shape of DeleteAccountContext. Locks: none, the save's own conditions guard it. Approved by the
# project owner 2026-12-21.
module Admin
  # What closing an academy or a private coach for good needs: the place, its coming sessions and the clients booked in them, its
  # weekly times, and the packages clients still use with their paid payments.
  class ClosePlaceContext < ApplicationContext
    # `versions`: id => the row's version (xmin) when it was read, for every row the save may change.
    Loaded = Data.define(:now, :provider, :sessions, :seats, :rules, :packages, :versions)

    SQL = <<~SQL.freeze
      WITH place AS MATERIALIZED (
        SELECT p.*, p.xmin::text AS row_version FROM providers p WHERE p.id = :provider_id
      ),
      ahead AS MATERIALIZED (
        SELECT s.id, s.coach_id, s.branch_id, s.kind, s.starts_at, s.xmin::text AS row_version
        FROM session_slots s WHERE s.provider_id = :provider_id AND s.status = 'open' AND s.starts_at > :now
      ),
      -- Who is booked in them: their sessions are cancelled and they are told.
      seats AS MATERIALIZED (
        SELECT b.client_id, b.subscription_id, a.id AS slot_id, c.full_name AS client_name, c.email, br.name AS branch_name
        FROM ahead a JOIN bookings b ON b.slot_id = a.id AND b.status = 'booked'
        JOIN clients c ON c.id = b.client_id JOIN branches br ON br.id = a.branch_id
      ),
      -- With sessions left, or with a session ahead that is cancelled: a package all booked, a single session.
      packages AS MATERIALIZED (
        SELECT s.id, s.client_id, s.sport, s.xmin::text AS row_version, pay.id AS payment_id, pay.xmin::text AS payment_version
        FROM subscriptions s
        LEFT JOIN payments pay ON pay.subscription_id = s.id AND pay.purpose = 'subscription' AND pay.status = 'paid' AND pay.refund_needed_at IS NULL
                               AND NOT EXISTS (SELECT 1 FROM payment_refunds r WHERE r.payment_id = pay.id)
        WHERE s.provider_id = :provider_id AND s.partner_type = 'training'
          AND ((s.status = 'active' AND s.provider_package_id IS NOT NULL AND s.ends_at > :now AND s.sessions_used < s.sessions_total)
               OR (s.status IN ('active', 'ended') AND s.id IN (SELECT subscription_id FROM seats)))
      )
      SELECT
        COALESCE((SELECT to_jsonb(place) FROM place), 'null') AS provider,
        (SELECT COALESCE(jsonb_agg(to_jsonb(a)), '[]') FROM ahead a) AS sessions,
        (SELECT COALESCE(jsonb_agg(to_jsonb(t)), '[]') FROM seats t) AS seats,
        (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', r.id, 'coach_id', r.coach_id, 'published', r.published, 'sport', r.sport, 'row_version', r.xmin::text)), '[]')
          FROM availability_rules r WHERE r.provider_id = :provider_id AND r.published) AS rules,
        (SELECT COALESCE(jsonb_agg(to_jsonb(k)), '[]') FROM packages k) AS packages
    SQL

    class << self
      def load(provider_id:, now:)
        found = row(SQL, provider_id: uuid(provider_id), now: now)
        return nil if found["provider"].nil?

        provider, sessions, rules, packages = found.values_at("provider", "sessions", "rules", "packages")
        Loaded.new(
          now: now,
          provider: models(Provider, [ provider.except("row_version") ]).first,
          sessions: sessions.map { _1.except("row_version") }, seats: found["seats"],
          rules: rules.map { _1.except("row_version") },
          packages: packages.map { _1.except("row_version", "payment_version") },
          versions: versions(packages, [ provider, *rules, *packages, *sessions ])
        )
      end

      private

      def versions(packages, rows)
        payments = packages.filter_map { [ _1["payment_id"], _1["payment_version"] ] if _1["payment_id"] }
        rows.to_h { [ _1["id"], _1["row_version"] ] }.merge(payments.to_h)
      end
    end
  end
end
