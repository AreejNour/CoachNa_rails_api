module ProviderApp
  # A session moves to another time, and to another coach or branch with it if asked. Its clients come along; who can't then
  # leaves it, gets it back and is asked to choose another time. Everyone is told. Everything is saved or nothing is.
  class MoveSessionOrchestrator
    ATTEMPTS = 3
    # Not unique: its weekly time got a session at the new start meanwhile, which then gives up its place.
    SOMEONE_ELSE_SAVED = [ SessionChangeWriter::Changed, ActiveRecord::Deadlocked, ActiveRecord::SerializationFailure, ActiveRecord::RecordNotUnique ].freeze
    Result = Data.define(:session, :owner, :people, :notified)

    def self.call(...) = new(...).call

    # `by`: the provider's GymUser, or a CoachNa AdminUser. `input`: from MoveSessionInputValidator.
    def initialize(provider:, by:, input:) = (@provider, @by, @input = provider, by, input)

    # Reads again when something changed between the read and the save.
    def call
      attempts = 0
      begin
        attempts += 1
        save
      rescue *SOMEONE_ELSE_SAVED => e
        raise(e.is_a?(ActiveRecord::RecordNotUnique) ? ApiError.new(409, "coach busy") : not_open) if attempts == ATTEMPTS

        @provider.reload # loaded at login, so it may be what changed
        retry
      end
    end

    private

    def save
      # Load
      context = SessionChangeContext.load(provider_id: @provider.id, session_id: @input.session_id, coach_id: @input.coach_id,
                                          branch_id: @input.branch_id, starts_at: @input.starts_at)
      change = SessionChangeDto.new(context, provider: @provider, now: Time.current)

      # Decide
      MoveSessionRulesValidator.call!(change, @input)
      same_session!(change.session)
      settled = SubscriptionService.new(change).follow_move(SessionService.who_comes(change))
      moved = SessionService.move(change, settled.people, by: @by, note: @input.note)
      notices = SessionNoticeService.new(change, by: @by).moved(settled.people, note: @input.note)

      # Save
      SessionChangeWriter.save!(SessionChangeMapper.moved(change, moved, settled, notices, by: @by))

      now = SessionListContext.one(provider_id: @provider.id, session_id: change.session.id)
      Result.new(session: now.sessions.first, owner: now.owner, people: settled.people, notified: settled.people.map { _1.booking.client_id }.uniq.size)
    end

    # Handed over, or moved to another branch, while we were saving: the owner looks again.
    def same_session!(session)
      seen = [ session.coach_id, session.branch_id, session.ends_at - session.starts_at ]
      @seen ||= seen
      raise not_open if seen != @seen
    end

    def not_open = ApiError.new(409, "session not open")
  end
end
