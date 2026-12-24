module ProviderApp
  # C: the owner opens an empty session of an open weekly time again ("Reopen"), so its next booking decides it afresh.
  class ReopenSessionOrchestrator
    ATTEMPTS = 3
    SOMEONE_ELSE_SAVED = [ ReopenSessionWriter::Changed, ActiveRecord::Deadlocked, ActiveRecord::SerializationFailure ].freeze
    Result = Data.define(:session, :owner)

    def self.call(...) = new(...).call

    # `by`: the provider's GymUser. `input`: from ReopenSessionInputValidator.
    def initialize(provider:, by:, input:) = (@provider, @by, @input = provider, by, input)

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
      now = Time.current
      loaded = ReopenSessionContext.load(provider_id: @provider.id, session_id: @input.session_id)

      # Decide
      ReopenSessionRulesValidator.call!(loaded, by: @by, now: now)

      # Save
      ReopenSessionWriter.save!(ReopenSessionMapper.call(loaded, now: now)) if loaded.decided # one already undecided: nothing to save

      after = SessionListContext.one(provider_id: @provider.id, session_id: loaded.id)
      Result.new(session: after.sessions.first, owner: after.owner)
    end
  end
end
