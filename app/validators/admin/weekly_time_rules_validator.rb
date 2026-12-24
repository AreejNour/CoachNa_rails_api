module Admin
  # Whether an admin may change this weekly time, from what was loaded. Stopping and removing one is always allowed. Its sport is
  # checked where it is chosen, in WeeklyTimeService.
  class WeeklyTimeRulesValidator
    def self.call!(week, action, time:, input:) = new(week, action, time, input).call!

    # `time`: as it is now; nil for a new one.
    def initialize(week, action, time, input) = (@week, @action, @time, @input = week, action, time, input)

    def call!
      refuse!(404, "weekly time not found") if @time.nil? && @action != :create
      if @input then check_form
      elsif @action == :publish then check_publish
      end
    end

    private

    def check_form
      @week.sport_id_of!(@input.sport) # a key CoachNa has, else a 400 on `sport`, from what the context read
      refuse!(404, "branch not found") unless @week.branch
      refuse!(404, "coach not found") unless @input.coach_id.nil? || (@week.coach&.coaches && @week.coach.status != "removed")
      refuse!(409, "branch is hidden") if @input.published && hidden?
      refuse!(400, "audience not offered") unless audience_offered?
      refuse!(409, "coach not at this branch") if @week.academy? && @week.calendar? && new_place? && !@week.coach_works_here? # A4: no coach, no branch to work at
    end

    def check_publish
      refuse!(409, "branch is hidden") if hidden?
      refuse!(409, "coach removed") if @week.academy? && @week.coach&.status == "removed"
    end

    def hidden? = @week.branch.status == "hidden"

    # With one type of session, every time gets it whatever was sent.
    def audience_offered? = @input.audience.nil? || @week.provider.audiences.one? || @week.provider.audiences.include?(@input.audience)

    # One that stays with its coach at its branch may be saved even if the coach has left the branch since.
    def new_place? = @time.nil? || [ @time.branch_id, @time.coach_id ] != [ @input.branch_id, @week.coach_of(@input.coach_id) ]

    def refuse!(status, message) = raise(ApiError.new(status, message))
  end
end
