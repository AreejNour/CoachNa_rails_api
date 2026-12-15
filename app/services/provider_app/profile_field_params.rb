module ProviderApp
  # Shared field validators used by ProfileParams.
  # All methods are public module functions.
  module ProfileFieldParams
    DESCRIPTION_MAX = 1000
    GENDER_POLICIES = %w[men women mixed].freeze
    WEEKDAYS        = %w[sun mon tue wed thu fri sat].freeze
    TIME            = /\A([01]\d|2[0-3]):[0-5]\d\z/

    def self.gender_policy(value)
      CoachApp::Input.invalid! unless GENDER_POLICIES.include?(value)
      value
    end

    # Returns [lat, lng].
    # A null location clears the saved position, for private coaches and academies only (+clearable+).
    def self.location(value, clearable: false)
      return [ nil, nil ] if value.nil? && clearable

      hash = plain_hash(value)
      lat  = hash["lat"]
      lng  = hash["lng"]
      CoachApp::Input.invalid! unless lat.is_a?(Numeric) && lng.is_a?(Numeric) &&
                                      lat.between?(-90, 90) && lng.between?(-180, 180)
      [ lat, lng ]
    end

    # { "sat" => { "open" => "08:00", "close" => "22:00" } }; a day left out is closed, and closing before
    # opening means after midnight. Private coaches and academies (+clearable+) can also clear them with null,
    # and can't send the same time twice. Gyms are left as they were.
    def self.working_hours(value, clearable: false)
      return nil if value.nil? && clearable

      hash = plain_hash(value)
      CoachApp::Input.invalid! if hash.empty?
      hash.each do |day, hours|
        CoachApp::Input.invalid! unless WEEKDAYS.include?(day.to_s)
        hours = plain_hash(hours)
        open  = hours["open"]
        close = hours["close"]
        CoachApp::Input.invalid! unless open.is_a?(String) && close.is_a?(String) &&
                                        open.match?(TIME) && close.match?(TIME) &&
                                        (!clearable || open != close)
      end
      hash
    end

    # Missing text (null, or only spaces) clears the description.
    def self.description(value)
      return nil if value.nil? || (value.is_a?(String) && value.valid_encoding? && value.strip.empty?)

      CoachApp::Input.trimmed(value, max: DESCRIPTION_MAX)
    end

    def self.plain_hash(value)
      CoachApp::Input.invalid! unless value.respond_to?(:to_unsafe_h) || value.is_a?(Hash)
      (value.respond_to?(:to_unsafe_h) ? value.to_unsafe_h : value).stringify_keys
    end
  end
end
