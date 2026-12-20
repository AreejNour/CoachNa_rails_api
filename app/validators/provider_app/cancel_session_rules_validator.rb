module ProviderApp
  # Whether the session may be cancelled, from what was loaded. With clients in it a new time is chosen instead, or the academy
  # gives it to another coach; that goes for CoachNa's admins too. Only a gym, an admin for a deactivated provider, and what is
  # left of a leaving academy coach are cancelled with clients in them.
  class CancelSessionRulesValidator
    include SessionChangeRules

    # `by`: the provider's GymUser, or a CoachNa AdminUser.
    def self.call!(change, input, by:) = new(change, input, by).call!

    def initialize(change, input, by) = (@change, @input, @by = change, input, by)

    def call!
      refuse!(404, "not found") unless session
      still_ahead!
      if @input.leaving
        refuse!(422, "not a leaving coach") unless leaving_coachs?
      elsif @change.held? && !clients_lose_it?
        refuse!(422, "new time required")
      end
    end

    private

    def leaving_coachs? = @change.provider.kind == "academy" && session.coach_id && session.coach_id != @change.owner&.id
    def clients_lose_it? = @change.gym? || (@by.is_a?(AdminUser) && @change.provider.status == "deactivated")
  end
end
