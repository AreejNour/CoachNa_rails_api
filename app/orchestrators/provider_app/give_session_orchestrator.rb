module ProviderApp
  # An academy's open session, not started yet, goes to another coach: same time, branch and clients. Its clients and both
  # coaches are told. Everything is saved or nothing is.
  class GiveSessionOrchestrator
    ATTEMPTS = 3
    SOMEONE_ELSE_SAVED = [ SessionChangeWriter::Changed, ActiveRecord::Deadlocked, ActiveRecord::SerializationFailure ].freeze
    Result = Data.define(:session, :owner, :notified)

    def self.call(...) = new(...).call

    # `by`: the provider's GymUser, or a CoachNa AdminUser. `input`: from GiveSessionInputValidator. `starts_at`: when the
    # session was in the list they chose it from; moved since, it isn't given away.
    def initialize(provider:, by:, input:, starts_at: nil) = (@provider, @by, @input, @starts_at = provider, by, input, starts_at)

    # Reads again when something changed between the read and the save.
    def call
      attempts = 0
      begin
        attempts += 1
        save
      rescue *SOMEONE_ELSE_SAVED
        raise ApiError.new(409, "session not open") if attempts == ATTEMPTS

        @provider.reload # loaded at login, so it may be what changed
        retry
      end
    end

    private

    def save
      # Load
      context = SessionChangeContext.load(provider_id: @provider.id, session_id: @input.session_id, coach_id: @input.coach_id)
      change = SessionChangeDto.new(context, provider: @provider, now: Time.current)

      # Decide
      GiveSessionRulesValidator.call!(change, starts_at: @starts_at)
      @starts_at ||= change.session.starts_at # also when we read again
      given = SessionService.give(change, by: @by, note: @input.note)
      notices = SessionNoticeService.new(change, by: @by).given(note: @input.note)

      # Save
      SessionChangeWriter.save!(SessionChangeMapper.call(change, given, notices))

      now = SessionListContext.one(provider_id: @provider.id, session_id: change.session.id)
      Result.new(session: now.sessions.first, owner: now.owner, notified: change.people.size)
    end
  end
end
