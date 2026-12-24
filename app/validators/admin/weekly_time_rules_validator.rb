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
      check_set
      check_start
    end

    # One start per time (owner 2026-12-24, S-Q3: the same start only; 5:00 and 5:30 may overlap), as the coach app's save: a time
    # can't start at the branch, weekday and start of another one that isn't in its set. The context reads them only when the time
    # is added or moved there. A private hour that isn't offered takes no start.
    def check_start
      taken = @week.same_start.any? do |other|
        other.id != @time&.id && !(@input.set_id && other.set_id == @input.set_id) && !(other.private? && !other.published)
      end
      raise ApiError.new(409, "start taken", weekday: @input.weekday, start: format("%02d:%02d", @input.from / 60, @input.from % 60)) if taken
    end

    # Sets (S-Q5): a session added to a time, or changed in it, keeps the time's branch, day, start, length and sport; one coach is in
    # one session of it at most; a time has 20 sessions at most. A new set is made in the coach app only.
    def check_set
      set_id = @time&.set_id
      refuse!(409, "not in this set") if @input.set_id != set_id && !(@time.nil? && @input.set_id)
      return if @input.set_id.nil?

      others = @week.times.select { _1.set_id == @input.set_id && _1.id != @time&.id }
      refuse!(404, "set not found") if (@time.nil? && others.empty?) || others.size != @input.set_with.size
      return if others.empty? # the one session left: a normal weekly slot

      shared = others.first
      same = [ @input.branch_id, @input.weekday, @input.from, @input.to ] == [ shared.branch_id, shared.weekday, shared.from, shared.to ] &&
             (@input.sport.nil? || @week.sport_id_of!(@input.sport) == shared.sport_id)
      refuse!(409, "set time") unless same
      refuse!(409, "set full") if @time.nil? && others.map(&:set_place).uniq.size >= ProviderApp::WeeklyTimesInputValidator::SESSIONS.max
      coach = @input.decide_later ? nil : @week.coach_of(@input.coach_id)
      refuse!(409, "coach twice") if coach && others.any? { _1.coach_id == coach }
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
