module ProviderApp
  # A session that has started is marked finished by its coach, the owner, or CoachNa's team. Its booked clients are asked
  # whether they came and how it was, once. Finished already: the session as it is, and nobody is asked again.
  class FinishSessionOrchestrator
    ATTEMPTS = 3
    SOMEONE_ELSE_SAVED = [ FinishSessionWriter::Changed, ActiveRecord::Deadlocked, ActiveRecord::SerializationFailure ].freeze
    # `notified`: how many clients were asked by this request.
    Result = Data.define(:session, :owner, :notified)

    def self.call(...) = new(...).call

    # `by`: the provider's GymUser, or a CoachNa AdminUser. `input`: from FinishSessionInputValidator.
    def initialize(provider:, by:, input:) = (@provider, @by, @input = provider, by, input)

    # Reads again when the session changed between the read and the save.
    def call
      attempts = 0
      begin
        attempts += 1
        save
      rescue *SOMEONE_ELSE_SAVED
        raise ApiError.new(409, "session changed") if attempts == ATTEMPTS

        retry
      end
    end

    private

    def save
      # Load
      context = FinishSessionContext.load(provider_id: @provider.id, session_id: @input.session_id)
      finish = FinishSessionDto.new(context, provider: @provider, by: @by, now: Time.current)

      # Decide
      FinishSessionRulesValidator.call!(finish)
      planned = SessionFinishService.new(finish).plan

      # Save
      FinishSessionWriter.save!(FinishSessionMapper.call(finish, planned)) if planned

      now = SessionListContext.one(provider_id: @provider.id, session_id: finish.session.id)
      Result.new(session: now.sessions.first, owner: now.owner, notified: planned ? planned.notices.size : 0)
    end
  end
end
