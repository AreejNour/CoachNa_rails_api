module ProviderApp
  # Whether the session may move to that time, coach and branch, from what was loaded.
  class MoveSessionRulesValidator
    include SessionChangeRules

    MIN_LEAD = 1.hour
    # With clients in the session: time to read the message before it starts.
    CLIENT_LEAD = 24.hours
    WINDOW = 30.days

    # `asking`: only to know who could come; then a session that is over is said before a wrong coach or branch.
    def self.call!(change, input, asking: false) = new(change, input).call!(asking)

    def initialize(change, input) = (@change, @input = change, input)

    def call!(asking)
      refuse!(404, "not found") unless session
      still_ahead! if asking
      place!
      still_ahead!
      refuse!(400, "invalid time") unless time_allowed?
      coach_free!
    end

    private

    # Another coach only in an academy, as when giving it away. Any active branch will do, also one the coach doesn't work at.
    def place!
      other_coach = @input.coach_id && @input.coach_id != @change.coach&.id
      refuse!(400, "invalid coach") if other_coach && !(@change.provider.kind == "academy" && can_take_it?)

      other_branch = @input.branch_id && @input.branch_id != session.branch_id
      refuse!(400, "branch not found") if other_branch && @change.new_branch&.status != "active"
    end

    def time_allowed?
      lead = @change.held? && !@change.gym? ? CLIENT_LEAD : MIN_LEAD
      @change.starts_at.between?(@change.now + lead, @change.now + WINDOW) && @change.starts_at != session.starts_at
    end
  end
end
