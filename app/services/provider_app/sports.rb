module ProviderApp
  # The sports a private coach or academy can teach: a fixed list CoachNa controls. Apps show
  # translated labels for these keys.
  module Sports
    KEYS = %w[football swimming tennis padel basketball volleyball martial_arts gymnastics athletics fitness yoga].freeze
    MAX  = 5

    # A private coach picks 1-5 sports. An academy picks one sport for everyone, or none to set
    # sports per coach (each coach 1-5, see #parse_coach).
    # Gyms don't have sports. Anything else is a 400.
    def self.parse(value, kind:)
      CoachApp::Input.invalid! unless value.is_a?(Array) && value.all? { |key| KEYS.include?(key) }
      CoachApp::Input.invalid! unless value.uniq.size == value.size

      case kind
      when "trainer" then CoachApp::Input.invalid! unless value.size.between?(1, MAX)
      when "academy" then CoachApp::Input.invalid! unless value.size <= 1
      else CoachApp::Input.invalid!
      end
      value
    end

    # A coach's own sports (per-coach academies): 0-5 known keys, no duplicates.
    def self.parse_coach(value)
      CoachApp::Input.invalid! unless value.is_a?(Array) && value.all? { |key| KEYS.include?(key) }
      CoachApp::Input.invalid! unless value.uniq.size == value.size && value.size <= MAX
      value
    end

    # Whether a provider's sports are enough to submit for review. A per-coach academy needs at
    # least one coaching member, and every coaching member needs a sport.
    def self.complete?(provider)
      case provider.kind
      when "trainer" then provider.sports.size.between?(1, MAX)
      when "academy"
        return true if provider.sports.size == 1

        coaching = provider.gym_users.coaching.to_a
        coaching.any? && coaching.all? { |member| member.sports.any? }
      else true
      end
    end
  end
end
