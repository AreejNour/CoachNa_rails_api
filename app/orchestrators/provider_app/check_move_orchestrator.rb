module ProviderApp
  # What a new time would mean, before moving the session: how many come along and how many can't. Refuses what moving it would.
  class CheckMoveOrchestrator
    def self.call(provider:, input:)
      # Load
      context = SessionChangeContext.load(provider_id: provider.id, session_id: input.session_id, coach_id: input.coach_id,
                                          branch_id: input.branch_id, starts_at: input.starts_at)
      change = SessionChangeDto.new(context, provider: provider, now: Time.current)

      # Decide
      MoveSessionRulesValidator.call!(change, input, asking: true)
      people = SessionService.who_comes(change)
      { moving: people.count(&:moved?), packageEnds: people.count { _1.why == "package_ends" }, busy: people.count { _1.why == "busy" },
        refunds: people.count { !_1.moved? && _1.single? } }
    end
  end
end
