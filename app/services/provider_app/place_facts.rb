module ProviderApp
  # D1: what a weekly time and its sessions say about the place at that time. `whole_place`: a women-only time where only women are
  # in the whole place (a "Women-only pool"), only with audience women. `covered`: a swimming time in a covered pool.
  module PlaceFacts
    COLUMNS = { whole_place: "bool", covered: "bool" }.freeze
    SWIMMING = "swimming".freeze
    WHOLE_PLACE_NOT_WOMEN = "Only a women-only session can be women-only pool.".freeze
    COVERED_NOT_SWIMMING = "Covered pool is for swimming times.".freeze

    # The columns a save writes, with their types.
    def self.columns = COLUMNS

    # A row's facts for a save.
    def self.row(facts) = facts.to_h.slice(*COLUMNS.keys)

    # A loaded row's facts (a model, or a WeeklyTimesDto row).
    def self.of(row) = { whole_place: row.whole_place == true, covered: row.covered == true }

    # As the apps get them.
    def self.json(row) = of(row).then { { wholePlace: _1[:whole_place], covered: _1[:covered] } }

    # The two flags as a request sends them (true, false or not sent = false): 400 when not a boolean, when the whole place is asked
    # for anyone but women, or covered for a sport sent that isn't swimming. One whose sport isn't sent gets it later: `allowed`
    # then keeps covered only on swimming.
    def self.read!(whole_place, covered, audience:, sport_key:)
      whole_place, covered = flag!(whole_place, :whole_place), flag!(covered, :covered)
      refuse!(WHOLE_PLACE_NOT_WOMEN, :whole_place) if whole_place && audience != "women"
      refuse!(COVERED_NOT_SWIMMING, :covered) if covered && sport_key.present? && sport_key != SWIMMING
      { whole_place: whole_place, covered: covered }
    end

    def self.flag!(raw, field) = raw.nil? ? false : ([ true, false ].include?(raw) ? raw : CoachApp::Input.invalid!(field))

    def self.refuse!(message, field)
      error = ApiError.new(400, message)
      error.field = field
      raise error
    end
    private_class_method :flag!, :refuse!

    # What a time may say: the whole place only for women, covered only for swimming. `sport_key`: the time's sport.
    def self.allowed(facts, audience:, sport_key:)
      { whole_place: facts[:whole_place] == true && audience == "women", covered: facts[:covered] == true && sport_key == SWIMMING }
    end
  end
end
