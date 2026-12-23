module ProviderApp
  # Whether the session may be cancelled, from what was loaded. Any open session that hasn't started may be cancelled, with or
  # without clients in it: every booked client gets their session back (SubscriptionService#give_back_all). Owner, 2026-12-23.
  class CancelSessionRulesValidator
    include SessionChangeRules

    # `by`: the provider's GymUser, or a CoachNa AdminUser.
    def self.call!(change, input, by:) = new(change, input, by).call!

    def initialize(change, input, by) = (@change, @input, @by = change, input, by)

    def call!
      refuse!(404, "not found") unless session
      still_ahead!
      refuse!(422, "not a leaving coach") if @input.leaving && !leaving_coachs?
    end

    private

    def leaving_coachs? = @change.provider.kind == "academy" && session.coach_id && session.coach_id != @change.owner&.id
  end
end
