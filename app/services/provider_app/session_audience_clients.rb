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

    # Mirrors coaches_api/src/training/person.ts personCanBook for a child: never outside the provider's ages; a
    # kids' class is open to them, any other class only when the provider said which ages it takes.
    def self.child_ok?(provider, audience, child)
      ages = provider.child_ages
      return false if ages && !child.age.between?(ages[:min], ages[:max])
      return true if audience.to_s == "kids"

      !ages.nil? && audience_ok?(audience, child.gender)
    end

    # A private client's id: the client's own, or "client:child" when the package is for their child.
    def self.parse_person(id)
      client_id, child_id = id.to_s.split(":", 2)
      [ client_id, child_id.presence ]
    end

    # => [{client_id:, source: :package | :single}], distinct; :package wins.
    # `sport`: the session's sport id, when known: only those whose package (or single session) goes with it.
    # `now` can be the session's own start: then only packages that are still running by then count.
    def self.told(provider:, kind:, audience:, now: Time.current, sport: nil)
      kind = kind.to_s
      package_ids = package_rows(provider, kind, audience, now, sport).map { |r| r["client_id"] }.uniq
      single_ids = single_price(provider, kind) ? single_rows(provider, audience, sport).map { |r| r["client_id"] }.uniq - package_ids : []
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
        WHERE #{package_where} AND pp.booking_type = 'private' AND #{person_sql(provider, audience)} AND #{sport_sql(sport)}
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

    def self.package_rows(provider, kind, audience, now, sport)
      connection.select_all(<<~SQL.squish, "told_package", [ provider.id, now, kind ]).to_a
        SELECT DISTINCT s.client_id
        FROM subscriptions s
        JOIN provider_packages pp ON pp.id = s.provider_package_id
        LEFT JOIN client_health_profiles h ON h.client_id = s.client_id
        LEFT JOIN client_children ch ON ch.id = s.child_id
        WHERE #{package_where} AND pp.booking_type = $3 AND #{person_sql(provider, audience)} AND #{sport_sql(sport)}
      SQL
    end

    def self.single_rows(provider, audience, sport)
      connection.select_all(<<~SQL.squish, "told_single", [ provider.id ]).to_a
        SELECT DISTINCT s.client_id
        FROM subscriptions s
        LEFT JOIN client_health_profiles h ON h.client_id = s.client_id
        LEFT JOIN client_children ch ON ch.id = s.child_id
        WHERE s.partner_type = 'training' AND s.provider_id = $1 AND s.provider_package_id IS NULL
          AND EXISTS (SELECT 1 FROM payments p WHERE p.subscription_id = s.id
                      AND p.purpose = 'subscription' AND p.status IN ('paid', 'refunded'))
          AND #{person_sql(provider, audience)} AND #{sport_sql(sport)}
      SQL
    end

    # SessionSport.same? for the subscription `s`.
    def self.sport_sql(sport)
      sport ? "(s.sport_id IS NULL OR s.sport_id = CAST(#{connection.quote(sport)} AS uuid))" : "TRUE"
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
    def self.person_sql(provider, audience)
      "(CASE WHEN s.child_id IS NULL THEN #{audience_sql(audience, 'h')} ELSE #{child_sql(provider, audience)} END)"
    end

    def self.child_sql(provider, audience)
      min, max = Provider.where(id: provider.id).pick(:child_min_age, :child_max_age)
      return "ch.deleted_at IS NULL AND #{audience.to_s == 'kids' ? 'TRUE' : 'FALSE'}" unless min && max

      today = connection.quote(ClientChild.today.iso8601)
      "ch.deleted_at IS NULL AND date_part('year', age(#{today}::date, ch.date_of_birth)) BETWEEN #{min.to_i} AND #{max.to_i} " \
        "AND #{audience_sql(audience, 'ch')}"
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

    private_class_method :package_where, :package_rows, :single_rows, :single_price, :sport_sql, :person_sql, :child_sql, :audience_sql, :connection
  end
end
