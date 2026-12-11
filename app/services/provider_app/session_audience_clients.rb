# Who is told about a new session, and which clients a coach can book a private session for.
#
# A client is told when they match the session audience (Node canBook) AND either
#   (a) hold an active training package of this provider for this kind with sessions left, or
#   (b) once bought a single session from this provider (refunded still counts) and the provider
#       still sells single sessions of this kind.
# Each group is one query; the audience is checked in SQL against client_health_profiles.gender.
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

    # => [{client_id:, source: :package | :single}], distinct; :package wins.
    def self.told(provider:, kind:, audience:, now: Time.current)
      kind = kind.to_s
      package_ids = package_rows(provider, kind, audience, now).map { |r| r["client_id"] }.uniq
      single_ids = single_price(provider, kind) ? single_rows(provider, audience).map { |r| r["client_id"] }.uniq - package_ids : []
      package_ids.map { |id| { client_id: id, source: :package } } + single_ids.map { |id| { client_id: id, source: :single } }
    end

    # => {total:, package:, single:}
    def self.preview(provider:, kind:, audience:)
      list = told(provider: provider, kind: kind, audience: audience)
      package = list.count { |r| r[:source] == :package }
      { total: list.size, package: package, single: list.size - package }
    end

    # => [{id:, name:, sessions_left:, ends_at:}] sorted by name. sessions_left is summed over the
    # client's active private packages; ends_at is the earliest (the one booking will draw from).
    def self.private_clients(provider:, audience:, now: Time.current)
      rows = connection.select_all(<<~SQL.squish, "private_clients", [ provider.id, now ]).to_a
        SELECT c.id, c.full_name,
               SUM(s.sessions_total - s.sessions_used) AS sessions_left,
               MIN(s.ends_at) AS ends_at
        FROM subscriptions s
        JOIN provider_packages pp ON pp.id = s.provider_package_id
        JOIN clients c ON c.id = s.client_id
        LEFT JOIN client_health_profiles h ON h.client_id = c.id
        WHERE #{package_where} AND pp.booking_type = 'private' AND #{audience_sql(audience)}
        GROUP BY c.id, c.full_name
        ORDER BY c.full_name, c.id
      SQL
      type = ActiveRecord::Type::DateTime.new
      rows.map { |r| { id: r["id"], name: r["full_name"], sessions_left: r["sessions_left"].to_i, ends_at: type.cast(r["ends_at"]) } }
    end

    def self.package_where
      "s.partner_type = 'training' AND s.provider_id = $1 AND s.status = 'active' AND s.ends_at > $2 " \
        "AND s.sessions_used < s.sessions_total"
    end

    def self.package_rows(provider, kind, audience, now)
      connection.select_all(<<~SQL.squish, "told_package", [ provider.id, now, kind ]).to_a
        SELECT DISTINCT s.client_id
        FROM subscriptions s
        JOIN provider_packages pp ON pp.id = s.provider_package_id
        LEFT JOIN client_health_profiles h ON h.client_id = s.client_id
        WHERE #{package_where} AND pp.booking_type = $3 AND #{audience_sql(audience)}
      SQL
    end

    def self.single_rows(provider, audience)
      connection.select_all(<<~SQL.squish, "told_single", [ provider.id ]).to_a
        SELECT DISTINCT s.client_id
        FROM subscriptions s
        LEFT JOIN client_health_profiles h ON h.client_id = s.client_id
        WHERE s.partner_type = 'training' AND s.provider_id = $1 AND s.provider_package_id IS NULL
          AND EXISTS (SELECT 1 FROM payments p WHERE p.subscription_id = s.id
                      AND p.purpose = 'subscription' AND p.status IN ('paid', 'refunded'))
          AND #{audience_sql(audience)}
      SQL
    end

    # Reads the live price (the provider object may be stale).
    def self.single_price(provider, kind)
      return nil unless KINDS.include?(kind)
      column = "single_#{kind}_price_piastres"
      Provider.where(id: provider.id).pick(column)
    end

    def self.audience_sql(audience)
      case audience.to_s
      when "mixed", "kids" then "TRUE"
      when "women" then "h.gender = 'female'"
      when "men" then "h.gender = 'male'"
      else "FALSE"
      end
    end

    def self.connection = ActiveRecord::Base.connection

    private_class_method :package_where, :package_rows, :single_rows, :single_price, :audience_sql, :connection
  end
end
