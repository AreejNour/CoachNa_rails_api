# Who is told about a new session, and which clients a coach can book a private session for.
#
# A client is told when they match the session audience (Node canBook) AND either
#   (a) hold an active training package of this provider for this kind with sessions left, or
#   (b) once bought a single session from this provider (refunded still counts) and the provider
#       still sells single sessions of this kind.
# Each group is one query; the audience is checked in SQL against client_health_profiles.gender, or, for a
# package or session bought for a child, against that child (see `child_sql`).
module ProviderApp
  class SessionAudienceClients
    KINDS = %w[group private].freeze

    # Mirrors coaches_api/src/training/audience.ts canBook: mixed and kids are for everyone; women
    # and men need a matching gender (no gender fails); anything else is denied.
    def self.audience_ok?(audience, gender)
      case audience.to_s
      when "mixed", "kids" then true
      when "women" then gender == "female"
      when "men" then gender == "male"
      else false
      end
    end

    # B: whether a child may join this session, by the place's age rules on the session's date (AgeRules, the same as
    # coaches_api childVerdict).
    # C: an undecided session (kind and audience NULL) lets the child in when any kind and audience it could become does.
    def self.child_may_join?(provider, slot, child)
      on = slot.starts_at.in_time_zone("Africa/Cairo").to_date
      rules = AgeRules.load(provider.id)
      kinds = slot.kind.nil? ? KINDS : [ slot.kind ]
      kinds.product(slot.audience.nil? ? offered(provider) : [ slot.audience ]).any? do |kind, audience|
        AgeRules.verdict(rules, child, kind: kind, audience: audience, sport_id: slot.sport_id, on: on,
                                       other_gender_max_age: AgeRules.other_gender_max_age(provider)).first
      end
    end

    # C: what an undecided session may still become: the audiences the provider offers.
    def self.offered(provider) = Array(provider.audiences).map(&:to_s) & AvailabilityRule::AUDIENCES

    # A private client's id: the client's own, or "client:child" when the package is for their child.
    def self.parse_person(id)
      client_id, child_id = id.to_s.split(":", 2)
      [ client_id, child_id.presence ]
    end

    # => [{client_id:, source: :package | :single}], distinct; :package wins.
    # `sport`: the session's sport id, when known: only those whose package (or single session) goes with it.
    # `now` can be the session's own start: then only packages that are still running by then count, and a child's age is
    # counted on that date (B; a preview without a time passes max(now, the session's day), so today at the earliest).
    # C: a session not decided yet (kind or audience nil) tells whoever could decide it: both kinds, any offered audience.
    def self.told(provider:, kind:, audience:, now: Time.current, sport: nil)
      return told_undecided(provider, audience, now, sport) if kind.nil?

      kind = kind.to_s
      person = person_sql(provider, audience, kind: kind, sport: sport, on: now)
      package_ids = package_rows(kind, person, provider, now, sport).map { |r| r["client_id"] }.uniq
      single_ids = single_price(provider, kind) ? single_rows(provider, person, sport).map { |r| r["client_id"] }.uniq - package_ids : []
      package_ids.map { |id| { client_id: id, source: :package } } + single_ids.map { |id| { client_id: id, source: :single } }
    end

    def self.told_undecided(provider, audience, now, sport)
      lists = KINDS.map { told(provider: provider, kind: _1, audience: audience, now: now, sport: sport) }.flatten
      package_ids = lists.select { _1[:source] == :package }.map { _1[:client_id] }.uniq
      single_ids = lists.select { _1[:source] == :single }.map { _1[:client_id] }.uniq - package_ids
      package_ids.map { |id| { client_id: id, source: :package } } + single_ids.map { |id| { client_id: id, source: :single } }
    end

    # => {total:, package:, single:}
    def self.preview(provider:, kind:, audience:, now: Time.current, sport: nil)
      list = told(provider: provider, kind: kind, audience: audience, now: now, sport: sport)
      package = list.count { |r| r[:source] == :package }
      { total: list.size, package: package, single: list.size - package }
    end

    # => [{id:, name:, sessions_left:, ends_at:}] sorted by name, one per person (a client and each child they
    # bought for; a child's id is "client:child"). sessions_left is summed over the
    # person's active private packages; ends_at is the earliest (the one booking will draw from). `now`: as `told`.
    def self.private_clients(provider:, audience:, now: Time.current, sport: nil)
      rows = connection.select_all(<<~SQL.squish, "private_clients", [ provider.id, now ]).to_a
        SELECT c.id, c.full_name, ch.id AS child_id, ch.first_name AS child_name,
               SUM(s.sessions_total - s.sessions_used) AS sessions_left,
               MIN(s.ends_at) AS ends_at
        FROM subscriptions s
        JOIN provider_packages pp ON pp.id = s.provider_package_id
        JOIN clients c ON c.id = s.client_id
        LEFT JOIN client_health_profiles h ON h.client_id = c.id
        LEFT JOIN client_children ch ON ch.id = s.child_id
        WHERE #{package_where} AND pp.booking_type = 'private' AND #{person_sql(provider, audience, kind: 'private', sport: sport, on: now)} AND #{sport_sql(sport)}
        GROUP BY c.id, c.full_name, ch.id, ch.first_name
        ORDER BY c.full_name, c.id, ch.first_name NULLS FIRST, ch.id
      SQL
      type = ActiveRecord::Type::DateTime.new
      rows.map do |r|
        child = r["child_id"]
        { id: child ? "#{r['id']}:#{child}" : r["id"], name: child ? "#{r['child_name']} (#{r['full_name']})" : r["full_name"],
          sessions_left: r["sessions_left"].to_i, ends_at: type.cast(r["ends_at"]) }
      end
    end

    def self.package_where
      "s.partner_type = 'training' AND s.provider_id = $1 AND s.status = 'active' AND s.ends_at > $2 " \
        "AND s.sessions_used < s.sessions_total"
    end

    def self.package_rows(kind, person, provider, now, sport)
      connection.select_all(<<~SQL.squish, "told_package", [ provider.id, now, kind ]).to_a
        SELECT DISTINCT s.client_id
        FROM subscriptions s
        JOIN provider_packages pp ON pp.id = s.provider_package_id
        LEFT JOIN client_health_profiles h ON h.client_id = s.client_id
        LEFT JOIN client_children ch ON ch.id = s.child_id
        WHERE #{package_where} AND pp.booking_type = $3 AND #{person} AND #{sport_sql(sport)}
      SQL
    end

    def self.single_rows(provider, person, sport)
      connection.select_all(<<~SQL.squish, "told_single", [ provider.id ]).to_a
        SELECT DISTINCT s.client_id
        FROM subscriptions s
        LEFT JOIN client_health_profiles h ON h.client_id = s.client_id
        LEFT JOIN client_children ch ON ch.id = s.child_id
        WHERE s.partner_type = 'training' AND s.provider_id = $1 AND s.provider_package_id IS NULL
          AND EXISTS (SELECT 1 FROM payments p WHERE p.subscription_id = s.id
                      AND p.purpose = 'subscription' AND p.status IN ('paid', 'refunded'))
          AND #{person} AND #{sport_sql(sport)}
      SQL
    end

    # SessionSport.same? for the subscription `s`.
    def self.sport_sql(sport)
      sport ? "s.sport_id = CAST(#{connection.quote(sport)} AS uuid)" : "TRUE"
    end

    # What a single session costs now, or nil when none is sold. Reads the live price (the provider object may be stale).
    def self.single_price(provider, kind)
      return nil unless KINDS.include?(kind)
      # Switched off by the admin: the page is hidden from everyone without a package, so they aren't told.
      return nil unless AppFeature.enabled?(AppFeature.for_kind(provider.kind))

      column = "single_#{kind}_price_piastres"
      Provider.where(id: provider.id).pick(column)
    end

    # The person the subscription is for: the client, or the child in `ch`.
    # C: audience nil (undecided) = any audience the provider offers.
    def self.person_sql(provider, audience, kind:, sport:, on:)
      if audience.nil?
        each = offered(provider).map { person_sql(provider, _1, kind: kind, sport: sport, on: on) }
        return each.empty? ? "FALSE" : "(#{each.join(" OR ")})"
      end

      "(CASE WHEN s.child_id IS NULL THEN #{audience_sql(audience, 'h')} ELSE #{child_sql(provider, audience, kind: kind, sport: sport, on: on)} END)"
    end

    # B: the place's age rules (one query by provider_id) as SQL on the child, their age on the Cairo date of `on`.
    def self.child_sql(provider, audience, kind:, sport:, on:)
      day = connection.quote(on.in_time_zone("Africa/Cairo").to_date.iso8601)
      rules = AgeRules.sql(AgeRules.load(provider.id), kind: kind, audience: audience, sport_id: sport, on_sql: "#{day}::date",
                                                    other_gender_max_age: AgeRules.other_gender_max_age(provider))
      "ch.deleted_at IS NULL AND #{rules}"
    end

    def self.audience_sql(audience, table)
      case audience.to_s
      when "mixed", "kids" then "TRUE"
      when "women" then "#{table}.gender = 'female'"
      when "men" then "#{table}.gender = 'male'"
      else "FALSE"
      end
    end

    def self.connection = ActiveRecord::Base.connection

    private_class_method :told_undecided, :offered, :package_where, :package_rows, :single_rows, :single_price, :sport_sql, :person_sql, :child_sql, :audience_sql, :connection
  end
end
