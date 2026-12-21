module ProviderApp
  # The request to save a coach's weekly times at one branch: the private week, groups, or both. Only what the request
  # itself says; whether it may be done is for WeeklyTimesRulesValidator. Every refusal is a 400 "validation failed".
  # A sport stays its key here, checked for its form only (no database, CLAUDE.md 3.2): WeeklyTimesDto#sport_id_of! turns it into
  # an id from what the context read, and an unknown key is a 400 on `sport` there.
  class WeeklyTimesInputValidator
    MAX_GROUPS = 20
    MAX_RANGES_PER_DAY = 4
    GRID_MINUTES = 15
    SEATS = (1..1000)
    WEEKDAYS = (0..6)

    # `time_ids`: the weekly times that are this group now. No weekday at all deletes it.
    Group = Data.define(:time_ids, :branch_id, :coach_id, :weekdays, :from, :to, :audience, :sport, :seats, :member_seats) do
      def deleted? = weekdays.empty?
    end
    # `days`: { weekday => [[from, to]] }. `busy`: [[weekday, from]]. `range_audiences`, `range_sports`: [[weekday, from, to, value]],
    # for the ranges that say one (a sport key).
    Week = Data.define(:branch_id, :coach_id, :session_minutes, :audience, :days, :busy, :range_audiences, :range_sports)
    Input = Data.define(:week, :groups) do
      def parts = [ week, *groups ].compact
      def branch_id = parts.first.branch_id
      # The owner can be nil in one part and an id in another.
      def coach_id = parts.filter_map(&:coach_id).first
      def time_ids = groups.flat_map(&:time_ids)
      def deleted_time_ids = groups.select(&:deleted?).flat_map(&:time_ids)
    end

    def self.call!(params) = new(params).call!

    def initialize(params) = @params = params

    def call!
      raw = @params[:groups] || []
      invalid!(:groups) unless raw.is_a?(Array) && raw.size <= MAX_GROUPS && raw.all? { object?(_1) }
      invalid!(:week) unless @params[:week].nil? || object?(@params[:week])
      invalid! if @params[:week].nil? && raw.empty?

      input = Input.new(week: @params[:week] && week(@params[:week]), groups: raw.map { group(_1) })
      invalid!(:branch_id) if input.parts.map(&:branch_id).uniq.size > 1 || input.parts.filter_map(&:coach_id).uniq.size > 1
      invalid!(:rule_ids) if input.time_ids.uniq.size != input.time_ids.size
      input
    end

    private

    def week(raw)
      invalid!(:session_minutes) unless Branch::SESSION_MINUTES.include?(raw[:sessionMinutes])
      days = days(raw[:days])
      Week.new(branch_id: id(raw[:branchId]), coach_id: id(raw[:coachId]), session_minutes: raw[:sessionMinutes], audience: audience(raw[:audience]),
               days: days, busy: busy(raw[:busy]),
               range_audiences: range_values(raw[:days], :audience) { audience(_1) }, range_sports: range_values(raw[:days], :sport) { sport_key(_1) })
    end

    def group(raw)
      ids = raw[:ruleIds] || []
      invalid!(:rule_ids) unless ids.is_a?(Array) && ids.all?(String)
      weekdays = raw[:weekdays]
      invalid!(:weekday) unless weekdays.is_a?(Array) && weekdays.uniq.size == weekdays.size && weekdays.all? { weekday?(_1) }
      invalid!(:weekday) if weekdays.empty? && ids.empty?
      seats, members = raw[:seats], raw[:memberSeats] || 0
      invalid!(:capacity) unless seats.is_a?(Integer) && SEATS.cover?(seats)
      invalid!(:member_seats) unless members.is_a?(Integer) && members.between?(0, seats)
      from, to = minutes(raw[:startTime]), minutes(raw[:endTime])
      invalid!(:start_time) unless from
      invalid!(:end_time) unless to && from < to
      sport = sport_key(raw[:sport]) unless raw[:sport].nil? || raw[:sport] == ""

      Group.new(time_ids: ids.map(&:downcase).uniq, branch_id: id(raw[:branchId]), coach_id: id(raw[:coachId]), weekdays: weekdays, from: from, to: to,
                audience: audience(raw[:audience]), sport: sport, seats: seats, member_seats: members)
    end

    def days(raw)
      invalid!(:days) unless raw.is_a?(Array) && raw.all? { object?(_1) }
      raw.each_with_object({}) do |day, days|
        invalid!(:weekday) unless weekday?(day[:weekday])
        invalid!(:days) if days.key?(day[:weekday])
        days[day[:weekday]] = ranges(day[:ranges])
      end
    end

    def ranges(raw)
      invalid!(:ranges) unless raw.is_a?(Array) && raw.size.between?(1, MAX_RANGES_PER_DAY) && raw.all? { object?(_1) }
      ranges = raw.map { [ grid_minutes(_1[:start]), grid_minutes(_1[:end]) ] }
      invalid!(:ranges) unless ranges.all? { |from, to| from && to && from < to }
      ranges.sort!
      invalid!(:ranges) if ranges.each_cons(2).any? { |a, b| b[0] < a[1] } # touching is fine
      ranges
    end

    # After `days`, which checked the shape.
    def range_values(raw, key)
      raw.flat_map do |day|
        day[:ranges].filter_map { [ day[:weekday], grid_minutes(_1[:start]), grid_minutes(_1[:end]), yield(_1[key]) ] unless _1[key].nil? }
      end
    end

    def busy(raw)
      return [] if raw.nil?

      invalid!(:busy) unless raw.is_a?(Array) && raw.all? { object?(_1) && weekday?(_1[:weekday]) && grid_minutes(_1[:start]) }
      raw.map { [ _1[:weekday], grid_minutes(_1[:start]) ] }
    end

    SPORT_KEY = /\A[a-z][a-z0-9_]{1,39}\z/
    def sport_key(raw) = raw.is_a?(String) && raw.match?(SPORT_KEY) ? raw : invalid!(:sport)
    def id(raw) = raw.is_a?(String) ? raw.downcase.presence : raw
    def audience(raw) = one_of(AvailabilityRule::AUDIENCES, raw, :audience)
    def one_of(allowed, value, field) = allowed.include?(value) ? value : invalid!(field)
    def weekday?(value) = value.is_a?(Integer) && WEEKDAYS.cover?(value)
    def object?(value) = value.respond_to?(:key?)

    # "HH:MM" as minutes of the day, else nil.
    def minutes(raw)
      return unless raw.is_a?(String) && raw.match?(ProfileFieldParams::TIME)

      hours, minutes = raw.split(":").map(&:to_i)
      (hours * 60) + minutes
    end

    def grid_minutes(raw) = minutes(raw)&.then { _1 if (_1 % GRID_MINUTES).zero? }

    def invalid!(field = nil) = CoachApp::Input.invalid!(field)
  end
end
