module ProviderApp
  # A coach (or the owner) accepts a client's request for another time: a one-off private session on the same purchase, or for a
  # move the coach's open session at that time. A request that is no longer pending, or no longer answerable (under an hour
  # before, or its session gone), goes the old way (Replacement.answer), which settles it, tells both sides and answers 409;
  # those are rare and handle money, so they keep their own code.
  class AcceptReplacementOrchestrator
    ATTEMPTS = 3
    SOMEONE_ELSE_SAVED = [ ReplacementWriter::Changed, ActiveRecord::Deadlocked, ActiveRecord::SerializationFailure ].freeze

    def self.call(...) = new(...).call

    def initialize(provider:, gym_user:, id:) = (@provider, @gym_user, @id = provider, gym_user, id)

    # Reads again when something changed between the read and the save.
    def call
      attempts = 0
      begin
        attempts += 1
        accept
      rescue *SOMEONE_ELSE_SAVED
        raise ApiError.new(409, "schedule changed, try again") if attempts == ATTEMPTS

        retry
      end
    end

    private

    def accept
      # Load
      now = Time.current
      loaded = ReplacementContext.load(provider_id: @provider.id, request_id: @id)

      # Decide
      ReplacementRulesValidator.call!(loaded, @gym_user)
      service = ReplacementService.new(loaded, now: now, by: @gym_user)
      return Replacement.answer(provider: @provider, gym_user: @gym_user, id: @id, action: "accept", now: now) unless service.acceptable_now?

      plan = service.accept

      # Save
      ReplacementWriter.save!(plan, by: @gym_user)
      { status: "accepted", slot: Replacement.new_slot_json(@provider, plan.new_booking[:id]) }
    end
  end
end
