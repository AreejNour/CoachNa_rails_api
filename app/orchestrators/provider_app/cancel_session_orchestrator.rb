module ProviderApp
  # An open session, not started yet, is cancelled. Whoever was booked gets it back, and everyone is told. Everything is saved or
  # nothing is.
  class CancelSessionOrchestrator
    ATTEMPTS = 3
    # Not unique: a gym client bought another membership while an ended one became current again.
    SOMEONE_ELSE_SAVED = [ SessionChangeWriter::Changed, ActiveRecord::Deadlocked, ActiveRecord::SerializationFailure, ActiveRecord::RecordNotUnique ].freeze
    Result = Data.define(:session, :owner, :notified)

    def self.call(...) = new(...).call

    # `by`: the provider's GymUser, or a CoachNa AdminUser. `input`: from CancelSessionInputValidator.
    def initialize(provider:, by:, input:) = (@provider, @by, @input = provider, by, input)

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
      context = SessionChangeContext.load(provider_id: @provider.id, session_id: @input.session_id, cancelling: true)
      change = SessionChangeDto.new(context, provider: @provider, now: Time.current)

      # Decide
      CancelSessionRulesValidator.call!(change, @input, by: @by)
      settled = SubscriptionService.new(change).give_back_all
      cancelled = SessionService.cancel(change, by: @by, reason: @input.reason, leaving: @input.leaving)
      notices = SessionNoticeService.new(change, by: @by).cancelled(settled.people, reason: @input.reason)

      # Save
      SessionChangeWriter.save!(SessionChangeMapper.cancelled(change, cancelled, settled, notices, by: @by))

      now = SessionListContext.one(provider_id: @provider.id, session_id: change.session.id)
      Result.new(session: now.sessions.first, owner: now.owner, notified: settled.people.map { _1.booking.client_id }.uniq.size)
    end
  end
end
