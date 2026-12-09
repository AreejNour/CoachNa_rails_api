module ProviderApp
  # The sports a private coach or academy can teach: a fixed list CoachNa controls. Apps show
  # translated labels for these keys.
  module Sports
    KEYS = %w[football swimming tennis padel basketball volleyball martial_arts gymnastics athletics fitness yoga].freeze
    MAX  = 5

    # A private coach picks 1-5 sports; an academy picks exactly one (per-coach sports come later).
    # Gyms don't have sports. Anything else is a 400.
    def self.parse(value, kind:)
      CoachApp::Input.invalid! unless value.is_a?(Array) && value.all? { |key| KEYS.include?(key) }
      CoachApp::Input.invalid! unless value.uniq.size == value.size

      case kind
      when "trainer" then CoachApp::Input.invalid! unless value.size.between?(1, MAX)
      when "academy" then CoachApp::Input.invalid! unless value.size == 1
      else CoachApp::Input.invalid!
      end
      value
    end

    # Whether a provider's sports are enough to submit for review.
    def self.complete?(provider)
      case provider.kind
      when "trainer" then provider.sports.size.between?(1, MAX)
      when "academy" then provider.sports.size == 1
      else true
      end
    end
  end
end
