module Admin
  # The icons a sport may have: lucide names both apps draw (lucide-react-native 1.88.0 in coaches_app and CoachNa_coach).
  # The admin layout has an `i-sport-<name>` symbol for each, with the same paths. Final list, none dropped:
  # goal waves circle-dot medal trophy volleyball hand-fist person-standing footprints dumbbell flower
  # award bike target mountain sailboat timer. (waves, person-standing and bike are lucide aliases of
  # waves-horizontal, person-arms-spread and person-cycling; the symbols use those drawings.)
  module SportIcons
    NAMES = %w[goal waves circle-dot medal trophy volleyball hand-fist person-standing footprints dumbbell flower
               award bike target mountain sailboat timer].freeze
    FALLBACK = "award".freeze

    def self.valid?(name) = NAMES.include?(name)
  end
end
