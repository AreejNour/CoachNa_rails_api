module ProviderApp
  # A4: the owner (or CoachNa) adds a new coach from a session, with the session's sport and branch and app access on (no invite is sent)
  # (A2), and puts them on the session: the same give-session save as choosing an existing coach. All in one transaction: when
  # the session can't be given (started, cancelled, moved meanwhile), no coach is added either.
  class AddCoachToSessionOrchestrator
    ATTEMPTS = 3
    Result = Data.define(:session, :owner, :notified, :coach)

    def self.call(...) = new(...).call

    # `by`: the provider's GymUser, or a CoachNa AdminUser. `input`: from NewCoachInputValidator. `starts_at`: as in
    # GiveSessionOrchestrator.
    def initialize(provider:, by:, input:, starts_at: nil) = (@provider, @by, @input, @starts_at = provider, by, input, starts_at)

    # Something changed between the read and the save: everything is undone, the coach too, and it starts again from Load.
    def call
      attempts = 0
      begin
        attempts += 1
        ActiveRecord::Base.transaction(requires_new: true) { save }
      rescue *GiveSessionOrchestrator::SOMEONE_ELSE_SAVED
        raise ApiError.new(409, "session not open") if attempts == ATTEMPTS

        @provider.reload
        retry
      end
    end

    private

    def save
      # Load
      loaded = NewCoachContext.load(provider_id: @provider.id, session_id: @input.session_id, phone: @input.phone)

      # Decide
      NewCoachRulesValidator.call!(loaded)

      # Save the coach: the academy's one add-a-coach save (AcademyCoaches.add!: sports within the academy's list, branch).
      coach = AcademyCoaches.add!(@provider, name: @input.name, phone: @input.phone, sports: [ loaded.sport_key ].compact,
                                             branch_ids: [ loaded.branch_id ], details: { gender: @input.gender }, app_access: true)

      # Then give the session to them, as GiveSessionOrchestrator does, in the same transaction.
      context = SessionChangeContext.load(provider_id: @provider.id, session_id: loaded.session_id, coach_id: coach.id)
      change = SessionChangeDto.new(context, provider: @provider, now: Time.current)
      GiveSessionRulesValidator.call!(change, starts_at: @starts_at)
      @starts_at ||= change.session.starts_at
      given = SessionService.give(change, by: @by, note: nil)
      notices = SessionNoticeService.new(change, by: @by).given(note: nil)
      SessionChangeWriter.save!(SessionChangeMapper.call(change, given, notices))

      now = SessionListContext.one(provider_id: @provider.id, session_id: loaded.session_id)
      Result.new(session: now.sessions.first, owner: now.owner, notified: change.people.size, coach: coach)
    end
  end
end
