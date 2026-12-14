require "set"

module ProviderApp
  # Turns a "working hours" week (days with time ranges + busy sessions) into one private rule per
  # session piece, and diffs those pieces against a coach's existing rules. Pure: it writes nothing.
  # Times are minutes of the day internally; weekdays are 0-6 with Sunday = 0.
  module WeekPlan
    TIME = ProfileFieldParams::TIME
    GRID_MINUTES = 15
    MAX_RANGES_PER_DAY = 4

    module_function

    # Validates the request and returns { branch:, coach_id:, session_minutes:, audience:, days:, busy:,
    # range_audiences:, range_sports: }. The last two are [[weekday, start, end, value]] for the ranges that say
    # who they are for, and which sport they are.
    def parse(params, provider:)
      branch = provider.branches.find_by(id: params[:branchId]) || raise(ApiError.new(404, "branch not found"))

      coach_id = nil
      if (raw_coach_id = params[:coachId].presence)
        coach = provider.gym_users.coaching.find_by(id: raw_coach_id)
        raise ApiError.new(404, "coach not found") unless coach
        coach_id = coach.id
      end

      session_minutes = params[:sessionMinutes]
      CoachApp::Input.invalid!(:session_minutes) unless Branch::SESSION_MINUTES.include?(session_minutes)

      audience = params[:audience]
      CoachApp::Input.invalid!(:audience) unless AvailabilityRule::AUDIENCES.include?(audience)

      { branch: branch, coach_id: coach_id, session_minutes: session_minutes, audience: audience,
        days: parse_days(params[:days]), busy: parse_busy(params[:busy]),
        range_audiences: parse_range_values(params[:days], :audience, AvailabilityRule::AUDIENCES),
        range_sports: parse_range_values(params[:days], :sport, Sports::KEYS) }
    end

    # { weekday => [[start, end], ...] } -> sorted [[weekday, start, end], ...] of whole sessions.
    def pieces(days, session_minutes)
      days.flat_map do |weekday, ranges|
        ranges.flat_map do |start_min, end_min|
          (start_min..(end_min - session_minutes)).step(session_minutes).map do |s|
            [ weekday, s, s + session_minutes ]
          end
        end
      end.sort
    end

    # existing_rules: the coach's private rules at the branch. clashes: [[weekday, start, end]] of the
    # coach's published rules at other branches. A piece is unpublished when busy or clashing.
    def diff(existing_rules, pieces, busy:, clashes:)
      remaining = existing_rules.group_by { |rule| rule_key(rule) }
      keep = []
      create = []

      pieces.each do |weekday, start_min, end_min|
        published = !busy.include?([ weekday, start_min ]) &&
                    clashes.none? { |c| c[0] == weekday && c[1] < end_min && start_min < c[2] }
        if (rule = remaining[[ weekday, start_min, end_min ]]&.shift)
          keep << [ rule, published ]
        else
          create << [ weekday, start_min, end_min, published ]
        end
      end

      { keep: keep, create: create, destroy: remaining.values.flatten }
    end

    def parse_days(raw)
      CoachApp::Input.invalid!(:days) unless raw.is_a?(Array)

      days = {}
      raw.each do |day|
        CoachApp::Input.invalid!(:days) unless day.respond_to?(:key?)
        weekday = day[:weekday]
        CoachApp::Input.invalid!(:weekday) unless weekday.is_a?(Integer) && weekday.between?(0, 6)
        CoachApp::Input.invalid!(:days) if days.key?(weekday)
        days[weekday] = parse_ranges(day[:ranges])
      end
      days
    end

    def parse_ranges(raw)
      CoachApp::Input.invalid!(:ranges) unless raw.is_a?(Array) && raw.size.between?(1, MAX_RANGES_PER_DAY)

      ranges = raw.map do |range|
        CoachApp::Input.invalid!(:ranges) unless range.respond_to?(:key?)
        start_min = minutes(range[:start]) or CoachApp::Input.invalid!(:ranges)
        end_min   = minutes(range[:end]) or CoachApp::Input.invalid!(:ranges)
        CoachApp::Input.invalid!(:ranges) unless start_min < end_min
        [ start_min, end_min ]
      end.sort

      # Touching ends are fine; any real overlap is not.
      ranges.each_cons(2) { |a, b| CoachApp::Input.invalid!(:ranges) if b[0] < a[1] }
      ranges
    end

    # Runs after parse_days, so the shape is already checked.
    def parse_range_values(raw, key, allowed)
      raw.flat_map do |day|
        day[:ranges].filter_map do |range|
          next if range[key].nil?

          CoachApp::Input.invalid!(key) unless allowed.include?(range[key])
          [ day[:weekday], minutes(range[:start]), minutes(range[:end]), range[key] ]
        end
      end
    end

    def parse_busy(raw)
      return Set.new if raw.nil?
      CoachApp::Input.invalid!(:busy) unless raw.is_a?(Array)

      raw.each_with_object(Set.new) do |entry, set|
        CoachApp::Input.invalid!(:busy) unless entry.respond_to?(:key?)
        weekday = entry[:weekday]
        start_min = minutes(entry[:start])
        CoachApp::Input.invalid!(:busy) unless weekday.is_a?(Integer) && weekday.between?(0, 6) && start_min
        set << [ weekday, start_min ]
      end
    end

    # "HH:MM" on the 15-minute grid -> minutes of the day, else nil.
    def minutes(raw)
      return nil unless raw.is_a?(String) && raw.match?(TIME)
      hours, mins = raw.split(":").map(&:to_i)
      (hours * 60) + mins if (mins % GRID_MINUTES).zero?
    end

    def rule_key(rule)
      [ rule.weekday, (rule.start_time.hour * 60) + rule.start_time.min, (rule.end_time.hour * 60) + rule.end_time.min ]
    end

    private_class_method :parse_days, :parse_ranges, :parse_range_values, :parse_busy, :minutes, :rule_key
  end
end
