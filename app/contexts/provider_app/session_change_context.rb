# Query shape: three queries of plain rows, approved by the project owner 2026-12-19: the session with its coaches, its clients,
# and what its coach has at that hour. Sports table: D1 join approved 2026-12-21; the added coach_sports
# subquery (the new coach's sport ids, by primary key, where the old `sports` column was read; sport_id goes to coach_takes_clients):
# approved 2026-12-22 (docs/superpowers/specs/sports-table/step1-unapproved-numbers.md, item 2).
module ProviderApp
  # Everything needed to give one session to another coach, to move it or to cancel it.
  class SessionChangeContext < ApplicationContext
    # `session`: a SessionSlot with its branch and weekly time loaded, or nil. `*version`: of their rows. `new_coach`, `new_branch`:
    # nil when nobody or nothing here has that id. `takes_clients`: whether a client could have chosen the new coach for this sport.
    # `new_coach_sport_ids`: the new coach's own sports (coach_sports); [] without one.
    # `places`: booked or being paid for. `starts_at`, `ends_at`: the hour it goes to. `at_that_hour`: the other open sessions then of
    # whoever will run it. `same_weekly_start`: the session its weekly time already has at that start, if any.
    Loaded = Data.define(:session, :version, :owner, :coach, :coach_version, :new_coach, :new_coach_version, :new_coach_sport_ids, :takes_clients, :new_branch,
                         :same_weekly_start, :starts_at, :ends_at, :places, :at_that_hour) do
      def self.nothing = new(**members.to_h { [ _1, nil ] }, new_coach_sport_ids: [], places: [], at_that_hour: [])
    end
    # One booking, with its client. The rest only when the session moves or is cancelled: `subscription` is what it was bought with,
    # `payment` a paid one nobody has flagged for a refund yet. `busy_then`, when it moves: whether the same person has another
    # session at the new hour.
    Place = Data.define(:booking, :version, :subscription, :payment, :busy_then)
    # `other_current`, when it is cancelled: for an ended gym membership, whether the client has another that isn't over.
    Bought = Data.define(:id, :version, :client_id, :provider_package_id, :partner_type, :status, :ends_at, :sessions_total, :sessions_used, :other_current)
    # `share`: a group booking's share of the group payment (group_purchase_people), for a seat the buyer paid: it is flagged
    # on that row, as the payment also paid for other people.
    Paid = Data.define(:id, :version, :amount_piastres, :refunded, :share)
    Other = Data.define(:id, :version, :kind, :starts_at, :booked_count, :branch_name)

    SESSION = %w[id branch_id coach_id rule_id starts_at ends_at kind status closed_at audience sport_id booked_count rule_starts_at].freeze
    PERSON = %w[id name status is_owner].freeze
    CANDIDATE = [ *PERSON, "coaches" ].freeze
    PLACE = %w[id name status].freeze

    def self.columns(table, names, prefix) = names.map { "#{table}.#{_1} AS #{prefix}_#{_1}" }.join(", ")
    private_class_method :columns

    SESSION_SQL = <<~SQL.freeze
      SELECT #{columns("s", SESSION, "session")}, s.xmin::text AS version, p.name AS branch_name, r.published AS rule_published,
             #{columns("o", PERSON, "owner")}, #{columns("c", PERSON, "coach")}, c.xmin::text AS coach_version,
             #{columns("n", CANDIDATE, "new")}, n.xmin::text AS new_version, #{columns("w", PLACE, "new_branch")},
             (SELECT COALESCE(jsonb_agg(cs.sport_id), '[]') FROM coach_sports cs WHERE cs.gym_user_id = n.id) AS new_sport_ids,
             m.id AS same_start_id, m.xmin::text AS same_start_version,
             CASE WHEN n.id IS NOT NULL THEN coach_takes_clients(s.provider_id, n.id, s.sport_id) END AS takes_clients, pv.kind AS provider_kind
      FROM session_slots s
      JOIN branches p ON p.id = s.branch_id
      CROSS JOIN LATERAL (SELECT kind FROM providers WHERE id = s.provider_id OFFSET 0) pv
      LEFT JOIN availability_rules r ON r.id = s.rule_id
      LEFT JOIN LATERAL (SELECT * FROM gym_users WHERE provider_id = s.provider_id AND is_owner LIMIT 1) o ON true
      -- No coach is the owner, except at an academy: nobody yet, the academy will choose (A4).
      LEFT JOIN gym_users c ON c.id = COALESCE(s.coach_id, CASE WHEN pv.kind <> 'academy' THEN o.id END) AND c.provider_id = s.provider_id
      LEFT JOIN gym_users n ON n.id = CAST(:coach_id AS uuid) AND n.provider_id = s.provider_id
      LEFT JOIN branches w ON w.id = CAST(:branch_id AS uuid) AND w.provider_id = s.provider_id
      LEFT JOIN session_slots m ON m.rule_id = s.rule_id AND m.starts_at = CAST(:starts_at AS timestamptz) AND m.id <> s.id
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

    # The same, with what each was bought with, and one more answer about it. `OFFSET 0` inside EXISTS: asked client by client,
    # through the indexes.
    def self.bought_sql(answer)
      <<~SQL.freeze
        SELECT b.id, b.status, b.client_id, b.xmin::text AS version, c.full_name, c.email, k.id AS child_id, k.first_name AS child_first_name,
               u.id AS bought_id, u.version AS bought_version, u.client_id AS bought_client_id, u.provider_package_id, u.partner_type, u.status AS bought_status,
               u.ends_at, u.sessions_total, u.sessions_used, p.id AS paid_id, p.version AS paid_version, p.amount_piastres,
               EXISTS (SELECT 1 FROM payment_refunds WHERE payment_id = p.id OFFSET 0) AS refunded,
               g.id AS share_id, g.version AS share_version, g.share_piastres, #{answer}
        FROM bookings b
        CROSS JOIN LATERAL (SELECT * FROM clients WHERE id = b.client_id OFFSET 0) c
        LEFT JOIN LATERAL (SELECT * FROM client_children WHERE id = b.child_id OFFSET 0) k ON true
        LEFT JOIN LATERAL (SELECT *, xmin::text AS version FROM subscriptions WHERE id = b.subscription_id OFFSET 0) u ON true
        LEFT JOIN LATERAL (
          SELECT *, xmin::text AS version FROM payments
          WHERE subscription_id = u.id AND purpose = 'subscription' AND status = 'paid' AND refund_needed_at IS NULL ORDER BY created_at LIMIT 1
        ) p ON true
        -- Paid by a group payment (Node migration 0135): no payment of its own, the person's share of the group's.
        LEFT JOIN LATERAL (
          SELECT gp.id, gp.xmin::text AS version, gp.share_piastres FROM group_purchase_people gp
          WHERE gp.subscription_id = u.id AND gp.payer = 'buyer' AND gp.refund_needed_at IS NULL AND p.id IS NULL
            AND EXISTS (SELECT 1 FROM payments gpay WHERE gpay.group_purchase_id = gp.group_purchase_id AND gpay.purpose = 'group' AND gpay.status = 'paid' OFFSET 0)
          OFFSET 0
        ) g ON true
        WHERE b.slot_id = :session_id AND b.status IN ('booked', 'pending_payment')
        ORDER BY b.created_at, b.id
      SQL
    end
    private_class_method :bought_sql

    MOVING_SQL = bought_sql(<<~SQL)
      EXISTS (
        SELECT 1 FROM bookings o CROSS JOIN LATERAL (SELECT status, starts_at, ends_at FROM session_slots WHERE id = o.slot_id OFFSET 0) t
        WHERE o.client_id = b.client_id AND o.child_id IS NOT DISTINCT FROM b.child_id AND o.status IN ('booked', 'pending_payment') AND o.slot_id <> b.slot_id
          AND t.status = 'open' AND t.starts_at < :ends_at AND t.ends_at > :starts_at
        OFFSET 0
      ) AS busy_then
    SQL

    CANCELLING_SQL = bought_sql(<<~SQL)
      u.status = 'ended' AND u.partner_type <> 'training' AND EXISTS (
        SELECT 1 FROM subscriptions WHERE client_id = u.client_id AND partner_type = u.partner_type AND status NOT IN ('ended', 'cancelled', 'payment_failed') AND id <> u.id OFFSET 0
      ) AS other_current
    SQL

    # What CoachCalendar.slots counts. A private coach's sessions carry their id or no coach at all; at an academy no coach is nobody (A4).
    OTHERS_SQL = <<~SQL.freeze
      SELECT s.id, s.xmin::text AS version, s.kind, s.starts_at, s.booked_count, p.name AS branch_name
      FROM session_slots s
      CROSS JOIN LATERAL (SELECT name FROM branches WHERE id = s.branch_id OFFSET 0) p
      WHERE s.provider_id = :provider_id AND s.status = 'open' AND (s.closed_at IS NULL OR s.booked_count > 0)
        AND (s.coach_id = CAST(:coach_id AS uuid) OR (:is_owner AND s.coach_id IS NULL))
        AND s.starts_at < :ends_at AND s.ends_at > :starts_at AND s.id <> :session_id
      ORDER BY s.starts_at, s.id
    SQL

    class << self
      # `coach_id`, `branch_id`: who and where it should go to, as sent; nil keeps its own. `starts_at`: its new time, nil when it
      # doesn't move. `cancelling`: without what its coach has at that hour.
      def load(provider_id:, session_id:, coach_id: nil, branch_id: nil, starts_at: nil, cancelling: false)
        row = rows(SESSION_SQL, provider_id: provider_id, session_id: uuid(session_id), coach_id: uuid(coach_id), branch_id: uuid(branch_id), starts_at: starts_at).first
        return Loaded.nothing unless row

        session, coach, new_coach = session(row), person(row, "coach"), person(row, "new", CANDIDATE)
        from = starts_at || session.starts_at
        academy = row["provider_kind"] == "academy"
        runner = new_coach || coach
        to = from + (session.ends_at - session.starts_at)
        Loaded.new(session: session, version: row["version"], owner: person(row, "owner"), coach: coach, coach_version: row["coach_version"],
                   new_coach: new_coach, new_coach_version: row["new_version"], new_coach_sport_ids: JSON.parse(row["new_sport_ids"]), takes_clients: row["takes_clients"],
                   new_branch: (Branch.instantiate(PLACE.to_h { [ _1, row["new_branch_#{_1}"] ] }) if row["new_branch_id"]),
                   same_weekly_start: ({ id: row["same_start_id"], version: row["same_start_version"] } if row["same_start_id"]),
                   starts_at: from, ends_at: to, places: places(session, from, to, moving: !starts_at.nil?, cancelling: cancelling),
                   at_that_hour: !cancelling && (coach_id.nil? || new_coach) && !(academy && runner.nil?) ? others(provider_id, session, runner, from, to, academy) : [])
      end

      private

      def session(row)
        session = SessionSlot.instantiate(SESSION.to_h { [ _1, row["session_#{_1}"] ] })
        session.association(:branch).target = Branch.instantiate("id" => session.branch_id, "name" => row["branch_name"])
        session.association(:rule).target = session.rule_id && AvailabilityRule.instantiate("id" => session.rule_id, "published" => row["rule_published"])
        session
      end

      def person(row, prefix, names = PERSON) = (GymUser.instantiate(names.to_h { [ _1, row["#{prefix}_#{_1}"] ] }) if row["#{prefix}_id"])

      def places(session, from, to, moving:, cancelling:)
        found = if moving then rows(MOVING_SQL, session_id: session.id, starts_at: from, ends_at: to)
        else rows(cancelling ? CANCELLING_SQL : BOOKINGS_SQL, session_id: session.id)
        end
        found.map { Place.new(booking: booking(_1), version: _1["version"], busy_then: _1["busy_then"], subscription: bought(_1), payment: paid(_1)) }
      end

      def paid(row)
        if row["paid_id"]
          Paid.new(id: row["paid_id"], version: row["paid_version"], amount_piastres: row["amount_piastres"], refunded: row["refunded"], share: false)
        elsif row["share_id"]
          Paid.new(id: row["share_id"], version: row["share_version"], amount_piastres: row["share_piastres"], refunded: false, share: true)
        end
      end

      def bought(row)
        return unless row["bought_id"]

        Bought.new(id: row["bought_id"], version: row["bought_version"], client_id: row["bought_client_id"], status: row["bought_status"], ends_at: row["ends_at"].in_time_zone,
                   other_current: row["other_current"], **row.slice("provider_package_id", "partner_type", "sessions_total", "sessions_used").symbolize_keys)
      end

      def booking(row)
        booking = Booking.instantiate({ "child_id" => nil, **row.slice("id", "status", "client_id", "child_id") })
        booking.association(:client).target = Client.instantiate("id" => row["client_id"], "full_name" => row["full_name"], "email" => row["email"])
        booking.association(:child).target = row["child_id"] && ClientChild.instantiate("id" => row["child_id"], "first_name" => row["child_first_name"])
        booking
      end

      # `coach`: nil for a provider without an owner, whose sessions have no coach either. At an academy a session with no coach is
      # nobody's (A4), not the owner's.
      def others(provider_id, session, coach, from, to, academy)
        rows(OTHERS_SQL, provider_id: provider_id, session_id: session.id, coach_id: coach&.id, is_owner: !academy && (coach.nil? || coach.is_owner), starts_at: from, ends_at: to)
          .map { Other.new(**_1.symbolize_keys, starts_at: _1["starts_at"].in_time_zone) } # as a model gives it: "Z" in the answer
      end
    end
  end
end
