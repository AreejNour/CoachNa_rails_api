module ProviderApp
  # What clients see about a coach besides their name and sports: man or woman, years of experience and
  # languages. Optional, all of it. The one place the rules live, shared by the provider API and the admin.
  module CoachDetails
    GENDERS = %w[male female].freeze
    LANGUAGES = %w[arabic english french german italian spanish].freeze
    MAX_YEARS = 60
    FIELDS = %i[gender experienceYears languages].freeze

    class << self
      # +given+ holds only the fields to change (API names); an explicit nil clears one. Returns the
      # attributes for GymUser. Anything malformed is a 400.
      def attributes(given)
        attrs = {}
        attrs[:gender] = gender(given[:gender]) if given.key?(:gender)
        attrs[:coaching_since] = since(given[:experienceYears]) if given.key?(:experienceYears)
        attrs[:languages] = languages(given[:languages]) if given.key?(:languages)
        attrs
      end

      # The fields a request carries, ready for #attributes.
      def given(params)
        FIELDS.select { params.key?(_1) }.index_with { params[_1] }
      end

      def json(user)
        { gender: user.gender, experienceYears: experience_years(user), languages: user.languages }
      end

      # The stored value is the year they started, so the count grows by itself.
      def experience_years(user)
        user.coaching_since && [ this_year - user.coaching_since, 0 ].max
      end

      private

      def gender(value)
        CoachApp::Input.invalid! unless value.nil? || GENDERS.include?(value)
        value
      end

      def since(years)
        return nil if years.nil?

        CoachApp::Input.invalid! unless years.is_a?(Integer) && years.between?(0, MAX_YEARS)
        this_year - years
      end

      def languages(value)
        ok = value.is_a?(Array) && value.all? { LANGUAGES.include?(_1) } && value.uniq.size == value.size
        CoachApp::Input.invalid! unless ok
        LANGUAGES & value
      end

      def this_year = Time.current.in_time_zone("Africa/Cairo").year
    end
  end
end
