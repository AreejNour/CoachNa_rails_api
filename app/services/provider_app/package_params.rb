module ProviderApp
  # Parses and validates the fields of a provider package. Prices in piastres, durations in days.
  # For trainer/academy providers (kind != "gym"), session fields are also required.
  # Gym packages keep session_count, booking_type and party_size as nil.
  module PackageParams
    NAME_MAX      = 100
    DURATION_MAX  = 3660
    BOOKING_TYPES = %w[group private].freeze

    def self.create(params, kind: "gym")
      base = {
        name:           CoachApp::Input.trimmed(params[:name], max: NAME_MAX),
        duration_days:  duration(params[:durationDays]),
        price_piastres: price(params[:pricePiastres])
      }

      if kind == "gym"
        base.merge(session_count: nil, booking_type: nil, party_size: nil)
      else
        session_fields(params).merge(base)
      end
    end

    def self.duration(value)
      CoachApp::Input.invalid! unless value.is_a?(Integer) && value.between?(1, DURATION_MAX)
      value
    end
    private_class_method :duration

    def self.price(value)
      CoachApp::Input.invalid! unless value.is_a?(Integer) && value.positive?
      value
    end
    private_class_method :price

    def self.session_fields(params)
      count = params[:sessionCount]
      CoachApp::Input.invalid! unless count.is_a?(Integer) && count >= 1

      booking_type = params[:bookingType]
      CoachApp::Input.invalid! unless BOOKING_TYPES.include?(booking_type)

      party_size = params[:partySize]
      if booking_type == "private"
        CoachApp::Input.invalid! unless party_size.is_a?(Integer) && party_size.between?(1, 3)
      else
        # group: party_size must be absent/nil
        CoachApp::Input.invalid! unless party_size.nil?
      end

      { session_count: count, booking_type: booking_type, party_size: party_size }
    end
    private_class_method :session_fields
  end
end
