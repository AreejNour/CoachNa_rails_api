module ProviderApp
  # Whether the session may go to that coach, from what was loaded.
  class GiveSessionRulesValidator
    include SessionChangeRules

    # `starts_at`: when the session was, as the one who gives it away saw it; nil when they didn't say.
    def self.call!(change, starts_at: nil) = new(change, starts_at).call!

    def initialize(change, starts_at) = (@change, @starts_at = change, starts_at)

    def call!
      refuse!(404, "not found") unless session
      still_ahead!
      refuse!(409, "session not open") if @starts_at && session.starts_at != @starts_at
      refuse!(400, "invalid coach") unless can_take_it?
      coach_free!
    end
  end
end
