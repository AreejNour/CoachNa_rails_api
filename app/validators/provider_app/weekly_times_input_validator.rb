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
    # `whole_place`, `covered`: see PlaceFacts; false when not sent.
    # C: `open`, a WeeklyTimesDto::Choices when the request sent `open` (an open time, or several sessions at once); nil = today's
    # fixed time.
    Group = Data.define(:time_ids, :branch_id, :coach_id, :weekdays, :from, :to, :audience, :sport, :seats, :member_seats, :whole_place, :covered, :open) do
      def initialize(open: nil, **) = super
      def deleted? = weekdays.empty?
    end
    # `days`: { weekday => [[from, to]] }. `busy`: [[weekday, from]]. `range_audiences`, `range_sports`, `range_whole_place`,
    # `range_covered`: [[weekday, from, to, value]], for the ranges that say one (a sport key; true for the last two).
    # C: `range_open`: [[weekday, from, to, Choices]] for the ranges that sent `open` (private only, several audiences or at once).
    Week = Data.define(:branch_id, :coach_id, :session_minutes, :audience, :days, :busy, :range_audiences, :range_sports, :range_whole_place, :range_covered, :range_open) do
      def initialize(range_open: [], **) = super
    end
    # `scope`: "branch" (one branch's times) or "academy" (A4: the academy-wide timetable, no branch, copied to every branch).
    # `schedule_by`: the academy's setting when the request was read (Provider#schedule_by, "coach" for every other place).
    Input = Data.define(:week, :groups, :scope, :schedule_by) do
      def parts = [ week, *groups ].compact
      def branch_id = parts.first.branch_id
      # Per coach, the owner can be nil in one part and an id in another (nil is the owner there).
      def coach_id = parts.filter_map(&:coach_id).first
      def academy? = scope == "academy"
      # A4: per branch or per academy the times have no coach: the academy chooses one for each booked session.
      def no_coach? = schedule_by != "coach"
      def time_ids = groups.flat_map(&:time_ids)
      def deleted_time_ids = groups.select(&:deleted?).flat_map(&:time_ids)
    end

    SCHEDULE_BY = %w[coach branch academy].freeze

    # `schedule_by`: the place's setting (A4), from the provider loaded at login: no query.
    def self.call!(params, schedule_by: "coach") = new(params, schedule_by).call!

    def initialize(params, schedule_by = "coach") = (@params, @schedule_by = params, schedule_by)

    def call!
      raw = @params[:groups] || []
      invalid!(:groups) unless raw.is_a?(Array) && raw.size <= MAX_GROUPS && raw.all? { object?(_1) }
      invalid!(:week) unless @params[:week].nil? || object?(@params[:week])
      invalid! if @params[:week].nil? && raw.empty?

      input = Input.new(week: @params[:week] && week(@params[:week]), groups: raw.map { group(_1) }, scope: scope, schedule_by: @schedule_by)
      invalid!(:branch_id) if input.parts.map(&:branch_id).uniq.size > 1 || input.parts.filter_map(&:coach_id).uniq.size > 1
      # A4: per branch or per academy nobody is put on a weekly time; per academy the times have no branch either.
      invalid!(:coach_id) if input.no_coach? && input.parts.any?(&:coach_id)
      invalid!(:branch_id) if input.academy? && input.parts.any?(&:branch_id)
      invalid!(:rule_ids) if input.time_ids.uniq.size != input.time_ids.size
      input
    end

    private

    # Per academy every save is of the academy-wide timetable ("academy"); any other place saves one branch's times.
    def scope
      asked = @params[:scope].presence || "branch"
      invalid!(:scope) unless SCHEDULE_BY.include?(@schedule_by) && asked == (@schedule_by == "academy" ? "academy" : "branch")
      asked
    end

    def week(raw)
      invalid!(:session_minutes) unless Branch::SESSION_MINUTES.include?(raw[:sessionMinutes])
      days = days(raw[:days])
      week_audience = audience(raw[:audience])
      raw[:days].each do |day|
        day[:ranges].each do |range|
          choices = open_choices(range[:open], group: false)
          place_facts(range, choices ? mirror(choices) : (range[:audience].nil? ? week_audience : audience(range[:audience])), range[:sport], choices)
        end
      end
      Week.new(branch_id: id(raw[:branchId]), coach_id: id(raw[:coachId]), session_minutes: raw[:sessionMinutes], audience: week_audience,
               days: days, busy: busy(raw[:busy]),
               range_audiences: range_values(raw[:days], :audience) { audience(_1) }, range_sports: range_values(raw[:days], :sport) { sport_key(_1) },
               range_whole_place: range_values(raw[:days], :wholePlace) { _1 }.select(&:last), range_covered: range_values(raw[:days], :covered) { _1 }.select(&:last),
               **(OpenTimes.ready? ? { range_open: range_values(raw[:days], :open) { open_choices(_1, group: false) } } : {}))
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
      choices = open_choices(raw[:open], group: true, seats: seats)
      # C: member seats only on a group-only time (design).
      invalid!(:member_seats) if choices && members.positive? && choices.kinds != [ "group" ]
      # C: what `open` says wins over `audience` (the app sends its first one there for older servers).
      audience = choices ? mirror(choices) : audience(raw[:audience])
      whole_place, covered = place_facts(raw, audience, sport, choices)

      Group.new(time_ids: ids.map(&:downcase).uniq, branch_id: id(raw[:branchId]), coach_id: id(raw[:coachId]), weekdays: weekdays, from: from, to: to,
                audience: audience, sport: sport, seats: seats, member_seats: members, whole_place: whole_place, covered: covered, open: choices)
    end

    # C: `open: {kinds, audiences, atOnce, groupSize}`, only once migration 0134 is in (before it, as today: not read). A group
    # entry allows group (and maybe private: "Client chooses"); a private range only private (ruling: a range is private time).
    # `groupSize` defaults to the group's seats. Nil when not sent: today's fixed time, one session at once.
    def open_choices(raw, group:, seats: nil)
      return if raw.nil? || !OpenTimes.ready?

      invalid!(:open) unless object?(raw)
      kinds, audiences, at_once = raw[:kinds], raw[:audiences], raw[:atOnce].nil? ? 1 : raw[:atOnce]
      invalid!(:kinds) unless list?(kinds, OpenTimes::KINDS, 2) && (group ? kinds.include?("group") : kinds == [ "private" ])
      invalid!(:audiences) unless list?(audiences, AvailabilityRule::AUDIENCES, 4)
      invalid!(:at_once) unless at_once.is_a?(Integer) && OpenTimes::AT_ONCE.cover?(at_once)
      size = raw[:groupSize].nil? ? seats : raw[:groupSize] if kinds.include?("group")
      invalid!(:group_size) unless size.nil? || (size.is_a?(Integer) && SEATS.cover?(size))
      ordered = ->(list, all) { all.select { list.include?(_1) } }
      WeeklyTimesDto::Choices.new(kinds: ordered.(kinds, OpenTimes::KINDS), audiences: ordered.(audiences, AvailabilityRule::AUDIENCES), at_once: at_once, group_size: size)
    end

    def list?(value, allowed, most) = value.is_a?(Array) && value.size.between?(1, most) && value.uniq.size == value.size && value.all? { allowed.include?(_1) }

    def mirror(choices) = OpenTimes.mirror_audience(choices.audiences)

    # D1: `wholePlace` only for women; `covered` refused on a sport sent that isn't swimming. A time whose sport isn't sent gets its
    # sport later: WeeklyTimeService keeps `covered` only on swimming (PlaceFacts.allowed).
    # C: a women-only pool time is for women only, never open on who it's for (owner, 2026-12-23).
    def place_facts(raw, audience, sport, choices = nil)
      facts = PlaceFacts.read!(raw[:wholePlace], raw[:covered], audience: audience, sport_key: sport.is_a?(String) ? sport : nil)
      invalid!(:whole_place) if facts[:whole_place] && choices && choices.audiences != [ "women" ]
      facts.values_at(:whole_place, :covered)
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
