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
      coach && coach.coaches && coach.status != "removed" && coach.id != @change.coach&.id && new_coach_teaches? &&
        (!@change.held? || @change.new_coach_takes_clients?)
    end

    # The new coach's own sports count, never the academy's list (sports table design, rule 1), as loaded. A session with no
    # sport goes with every coach.
    def new_coach_teaches? = session.sport_id.nil? || @change.new_coach_sport_ids.include?(session.sport_id)

    def coach_free!
      clash = @change.clashes.first
      raise ApiError.new(409, "coach busy", conflict: { startsAt: clash.starts_at.iso8601, branchName: clash.branch_name }) if clash
    end

    def refuse!(status, message) = raise(ApiError.new(status, message))
  end
end
