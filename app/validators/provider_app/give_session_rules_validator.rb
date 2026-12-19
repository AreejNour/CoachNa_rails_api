module ProviderApp
  # Whether the session may go to that coach, from what was loaded.
  class GiveSessionRulesValidator
    # `starts_at`: when the session was, as the one who gives it away saw it; nil when they didn't say.
    def self.call!(change, starts_at: nil) = new(change, starts_at).call!

    def initialize(change, starts_at) = (@change, @starts_at = change, starts_at)

    def call!
      refuse!(404, "not found") unless session
      refuse!(409, "session already started") if session.starts_at <= @change.now
      refuse!(409, "session not open") if session.status != "open" || (@starts_at && session.starts_at != @starts_at)
      refuse!(400, "invalid coach") unless can_take_it?
      busy!(@change.clashes.first) if @change.clashes.any?
    end

    private

    def session = @change.session

    # Somebody who coaches here and teaches its sport, and isn't its coach already. With a client in it, only one that clients
    # could have chosen themselves.
    def can_take_it?
      coach = @change.new_coach
      coach && coach.coaches && coach.status != "removed" && coach.id != @change.coach&.id && teaches?(coach) &&
        (!@change.held? || @change.new_coach_takes_clients?)
    end

    # Where the academy has its own list of sports, every coach teaches them.
    def teaches?(coach) = session.sport.nil? || @change.provider.sports.any? || coach.sports.include?(session.sport)

    def busy!(clash) = raise(ApiError.new(409, "coach busy", conflict: { startsAt: clash.starts_at.iso8601, branchName: clash.branch_name }))
    def refuse!(status, message) = raise(ApiError.new(status, message))
  end
end
