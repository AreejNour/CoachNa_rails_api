module ProviderApp
  # An academy coach is removed (by the owner in the coach app, or by an admin): they can't sign in, teach nothing, their weekly
  # times stop and their sessions ahead go, booked ones aside; the sports of the place follow. Everything is saved or nothing is.
  # The callers check who may do it.
  class RemoveCoachOrchestrator
    ATTEMPTS = 3
    SOMEONE_ELSE_SAVED = [ RemoveCoachWriter::Changed, ActiveRecord::Deadlocked, ActiveRecord::SerializationFailure ].freeze

    def self.call(...) = new(...).call

    def initialize(provider:, coach:) = (@provider, @coach = provider, coach)

    # Reads again when something changed between the read and the save; each try is its own savepoint.
    def call
      attempts = 0
      begin
        attempts += 1
        ActiveRecord::Base.transaction(requires_new: true) { remove }
      rescue *SOMEONE_ELSE_SAVED
        raise ApiError.new(409, "coaches changed, try again") if attempts == ATTEMPTS

        retry
      end
      nil
    end

    private

    def remove
      RemoveCoachWriter.lock_place!(@provider.id)

      # Load
      loaded = RemoveCoachContext.load(provider_id: @provider.id, coach_id: @coach.id, now: Time.current)
      service = loaded && CoachRemovalService.new(loaded)

      # Decide
      RemoveCoachRulesValidator.call!(loaded, service)
      plan = service.plan

      # Save
      RemoveCoachWriter.save!(plan)
    end
  end
end
