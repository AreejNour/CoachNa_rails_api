module ProviderApp
  # What every change to a session asks, from what was loaded (`@change`, a SessionChangeDto).
  module SessionChangeRules
    private

    def session = @change.session

    def still_ahead!
      refuse!(409, "session already started") if session.starts_at <= @change.now
      refuse!(409, "session not open") if session.status != "open"
    end

    # Somebody who coaches here and teaches its sport, and isn't its coach already. With a client in it, only one that clients
    # could have chosen themselves.
    def can_take_it?
      coach = @change.new_coach
      coach && coach.coaches && coach.status != "removed" && coach.id != @change.coach&.id && teaches?(coach) &&
        (!@change.held? || @change.new_coach_takes_clients?)
    end

    # Where the academy has its own list of sports, every coach teaches them.
    def teaches?(coach) = session.sport.nil? || @change.provider.sports.any? || coach.sports.include?(session.sport)

    def coach_free!
      clash = @change.clashes.first
      raise ApiError.new(409, "coach busy", conflict: { startsAt: clash.starts_at.iso8601, branchName: clash.branch_name }) if clash
    end

    def refuse!(status, message) = raise(ApiError.new(status, message))
  end
end
