module ProviderApp
  # Parses and validates the fields of a provider package. Prices in piastres, durations in days.
  # For trainer/academy providers (kind != "gym"), session fields are also required.
  # Gym packages keep session_count, booking_type and party_size as nil.
  module PackageParams
    NAME_MAX      = 100
    DURATION_MAX  = 3660
    PRICE_MAX     = 100_000_000 # EGP 1,000,000 in piastres
    SESSIONS_MAX  = 1000
    BOOKING_TYPES = %w[group private].freeze

    def self.create(params, kind: "gym")
      base = {
        name:           CoachApp::Input.field(:name) { CoachApp::Input.trimmed(params[:name], max: NAME_MAX) },
        duration_days:  duration(params[:durationDays]),
        price_piastres: price(params[:pricePiastres])
      }

      if kind == "gym"
        base.merge(session_count: nil, booking_type: nil, party_size: nil)
      else
        session_fields(params).merge(base)
      end
    end

    # Packages per branch: the package's branch. `packages_by`: the provider's setting read under its row lock
    # (PackagesController#locked). Branch mode: one of the provider's active branches (another provider's: 404); academy
    # mode: none. Anything else is 400 "invalid branch". `current`: an edited package's own branch, kept even when hidden since
    # (review fix 3: its owner can still change it in place or remove it); moving to a hidden branch is refused.
    def self.branch_id(params, provider:, packages_by:, current: nil)
      raw = params[:branchId]
      if packages_by != "branch"
        raise ApiError.new(400, "invalid branch") unless raw.nil?

        return nil
      end
      raise ApiError.new(400, "invalid branch") unless raw.is_a?(String) && raw.match?(/\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/)

      branch = Branch.find_by(id: raw)
      raise ApiError.new(404, "not found") unless branch && branch.provider_id == provider.id
      raise ApiError.new(400, "invalid branch") unless branch.status == "active" || branch.id == current

      branch.id
    end

    def self.duration(value)
      CoachApp::Input.invalid!(:duration) unless value.is_a?(Integer) && value.between?(1, DURATION_MAX)
      value
    end
    private_class_method :duration

    def self.price(value)
      CoachApp::Input.invalid!(:price) unless value.is_a?(Integer) && value.between?(1, PRICE_MAX)
      value
    end
    private_class_method :price

    def self.session_fields(params)
      count = params[:sessionCount]
      CoachApp::Input.invalid!(:sessions) unless count.is_a?(Integer) && count.between?(1, SESSIONS_MAX)

      booking_type = params[:bookingType]
      CoachApp::Input.invalid!(:booking_type) unless BOOKING_TYPES.include?(booking_type)

      party_size = params[:partySize]
      if booking_type == "private"
        CoachApp::Input.invalid!(:party_size) unless party_size.is_a?(Integer) && party_size.between?(1, 3)
      else
        # group: party_size must be absent/nil
        CoachApp::Input.invalid!(:party_size) unless party_size.nil?
      end

      { session_count: count, booking_type: booking_type, party_size: party_size,
        sport_id: SessionSport.parse(params[:sport]) } # settled by SessionSport.package_attrs
    end
    private_class_method :session_fields
  end
end
