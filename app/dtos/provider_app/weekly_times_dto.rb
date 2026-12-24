module ProviderApp
  # What was loaded, by name: the coach, their weekly times as they are now, and their coming sessions.
  class WeeklyTimesDto
    # `from` and `to` are minutes of the day. `version`: see WeeklyTimesContext; nil for a new one.
    # `whole_place`, `covered`: see PlaceFacts. `timetable_id`: A4, the academy-wide time this one is the copy of at its branch.
    # C: `choices`, an open time's (or several-at-once) Choices; nil for a fixed time with one session at once, as every time was
    # before. `kind`, `audience` and `capacity` of an open time are the old one-choice columns' mirror (availability_rules_mirror).
    Choices = Data.define(:kinds, :audiences, :at_once, :group_size) do
      def open? = kinds.size > 1 || audiences.size > 1
    end

    # Sets: `set_id`, `set_place`, the set this time is a session of (SessionSets); nil for a time with one session.
    WeeklyTime = Data.define(:id, :branch_id, :coach_id, :kind, :weekday, :from, :to, :capacity, :member_seats, :audience, :sport_id, :published, :note, :version,
                             :whole_place, :covered, :timetable_id, :choices, :set_id, :set_place) do
      def initialize(capacity: nil, member_seats: 0, sport_id: nil, note: nil, version: nil, whole_place: false, covered: false, timetable_id: nil, choices: nil,
                     set_id: nil, set_place: nil, **) = super

      # C: what the time allows; a fixed time one kind and one audience. `open?`: the first booking of each session decides it.
      def kinds = choices ? choices.kinds : [ kind ]
      def audiences = choices ? choices.audiences : [ audience ]
      def at_once = choices ? choices.at_once : 1
      def group_size = choices ? choices.group_size : (capacity.to_i + member_seats.to_i if group?)
      def open? = choices&.open? || false

      def group? = kind == "group"
      def private? = kind == "private"
      def start_time = Time.utc(2000, 1, 1, from / 60, from % 60)
      def end_time = Time.utc(2000, 1, 1, to / 60, to % 60)
      def seconds = (to - from) * 60
      def same_hour?(other) = weekday == other.weekday && from < other.to && other.from < to
    end

    # C: `place`, which of the time's `at_once` sessions at that start (1 before C); `decided_at`, nil while undecided (kind and
    # audience nil, capacity 0).
    Session = Data.define(:id, :branch_id, :coach_id, :rule_id, :rule_starts_at, :kind, :starts_at, :ends_at, :capacity, :booked_count, :status, :cancelled_at,
                          :closed_at, :audience, :sport_id, :rescheduled_at, :coach_changed_at, :bookings, :version, :whole_place, :covered, :place, :decided_at) do
      def initialize(whole_place: false, covered: false, place: 1, decided_at: nil, **) = super
      def decided? = !kind.nil?
      def open? = status == "open"
      # Moved to another time or given to another coach by the owner, on purpose.
      def moved? = !!(rescheduled_at || coach_changed_at)
      def booked? = bookings.booked
      # Somebody is booked in it, or is paying for it right now.
      def held? = booked_count.positive? || bookings.held
      # Never booked by anyone: a booking that was cancelled still points at its session.
      def untouched? = booked_count.zero? && !bookings.any
      def overlaps?(other) = starts_at < other.ends_at && other.starts_at < ends_at
    end

    # `place_sport_ids`: the place's own sports (provider_sports), in position order. `sport_keys`: sport id => key, for the answer.
    attr_reader :provider, :now, :branch, :coach, :owner, :times, :sessions, :place_sport_ids, :sport_keys

    def initialize(loaded, provider:, user:)
      @provider, @user, @now = provider, user, loaded.now
      @branches = loaded.branches.index_by(&:id)
      @branch = @branches[loaded.branch_id]
      @owner = loaded.members.find(&:is_owner)
      @coach_id = loaded.coach_id
      @no_coach = loaded.no_coach
      @loaded = loaded
      @coach = loaded.members.find { _1.id == @coach_id }
      @assigned_ids, @roles = loaded.assigned_ids, loaded.roles
      @coach_sports, @place_sport_ids, @sport_keys = loaded.coach_sports, loaded.place_sports, loaded.sport_keys
      @times = loaded.times.map { weekly_time(_1, loaded.versions) }
      @same_start = loaded.same_start.map { |row, version| weekly_time(row, { row.id => version }) }
      @sessions = loaded.sessions.map { session(_1, loaded) }
    end

    def gym? = provider.kind == "gym"
    def academy? = provider.kind == "academy"

    # A4: the times saved have no coach (the academy times per branch or per academy): the academy chooses one for each booked
    # session. They have no calendar: no hours taken, nothing they are booked for elsewhere, no branch to work at.
    def no_coach? = @no_coach
    def calendar? = !no_coach?

    # Whose times these are. A private coach (and a gym) is both no coach at all and their own id; at an academy no coach is
    # nobody's (A4), and the owner's own times carry the owner's id.
    def coach_ids
      @coach_ids ||= if no_coach? then [ nil ]
      elsif academy? then [ @coach_id || owner&.id ]
      elsif @coach_id.nil? || @coach_id == owner&.id then [ nil, owner&.id ].uniq
      else [ @coach_id ]
      end
    end

    def coach_is_owner? = coach_ids.include?(nil)
    def of_coach?(row) = coach_ids.include?(row.coach_id)

    # The coach a time asked for is saved with: at an academy timetabled per coach, the owner's id for the owner (who is sent as
    # no coach); else as sent.
    def coach_of(asked) = academy? && calendar? ? (asked || owner&.id) : asked
    def asks_this_coach?(part) = coach_ids.include?(coach_of(part.coach_id))

    def branch_of(time) = @branches[time.branch_id]

    # ---- A4: the academy-wide timetable (loaded by WeeklyTimesContext.load_academy)

    # The branches the timetable is copied to, in id order; nil when this is one branch's week.
    def active_branch_ids = @loaded.active_branch_ids
    def academy_wide? = !active_branch_ids.nil?

    # timetable id => { branch id => that branch's copy }.
    def timetable = @timetable ||= times.select(&:timetable_id).group_by(&:timetable_id).transform_values { _1.index_by(&:branch_id) }

    # The copy that stands for each academy-wide time: the one at the first active branch (in id order) that has it, as the list
    # shows it. timetable id => copy. A time with no copy at an open branch has none.
    def representatives
      @representatives ||= timetable.filter_map do |id, copies|
        copy = active_branch_ids.lazy.filter_map { copies[_1] }.first
        [ id, copy ] if copy
      end.to_h
    end

    # The branch the academy-wide times are decided at, once, before they are copied to every branch.
    def template_branch_id = active_branch_ids.first

    # The same week as one branch sees it: each academy-wide time once, at the template branch, with no sessions (deciding the
    # times never looks at them). AcademyTimetableService copies what is decided to every branch.
    def template
      @template ||= begin
        rows = representatives.values.map { |copy| AvailabilityRule.instantiate(rule_row(copy.id).attributes.merge("branch_id" => template_branch_id)) }
        WeeklyTimesDto.new(@loaded.with(branch_id: template_branch_id, times: rows, sessions: [], bookings: {}, active_branch_ids: nil), provider: provider, user: @user)
      end
    end

    # The id of a sport key from the request, from the sports the context read (no query). Nil for none; an unknown key is a
    # 400 on `sport`, as the input check gives.
    def sport_id_of!(key)
      return nil if key.nil?

      (@sport_ids_by_key ||= @sport_keys.invert).fetch(key) { CoachApp::Input.invalid!(:sport) }
    end

    # A loaded member's own sport ids (coach_sports), in position order.
    def sport_ids_of(member) = @coach_sports.fetch(member.id, [])

    # The sport key of an id, from what the context read.
    def sport_key_of(id) = @sport_keys[id]

    # ---- Sets (SessionSets)

    # The branch's weekly times at the starts being saved, and every row of the sets the save names, whoever's they are; per
    # academy none (every copy is in `times`).
    attr_reader :same_start

    # Whether every row of this set at this branch was loaded, so that the save can tell which of them it no longer names.
    def whole_set?(branch_id, set_id) = @loaded.set_keys == :all || @loaded.set_keys.include?([ branch_id, set_id ])

    # A coach put on a time (SETS_SQL): nil for one who isn't the place's, else { "takes" => bool, "here" => bool }.
    def coach_check(coach_id, sport_key) = @loaded.coaches["#{coach_id}:#{sport_key}"]

    def coach_works_here?
      member = coach || (owner unless owner&.status == "removed")
      !member.nil? && @assigned_ids.include?(member.id)
    end

    def allows?(permission, branch_id)
      @user.is_owner || @roles.any? { _1["branch_id"] == branch_id && _1["permissions"].include?(permission) }
    end

    private

    def rule_row(id) = @loaded.times.find { _1.id == id }

    def weekly_time(row, versions)
      WeeklyTime.new(**row.slice(:id, :branch_id, :coach_id, :kind, :weekday, :capacity, :member_seats, :audience, :sport_id, :published, :note, :timetable_id).symbolize_keys,
                     **PlaceFacts.of(row), from: minutes(row.start_time), to: minutes(row.end_time), version: versions.fetch(row.id), choices: self.class.choices_of(row),
                     **%i[set_id set_place].zip(SessionSets.of(row)).to_h)
    end

    # C: a rule row's Choices (nil for a fixed time with one session at once, and before migration 0134).
    def self.choices_of(row)
      return unless row.has_attribute?(:kinds) && row.kinds

      choices = Choices.new(kinds: row.kinds, audiences: row.audiences, at_once: row.at_once, group_size: row.group_size)
      choices unless !choices.open? && choices.at_once == 1
    end

    def session(row, loaded)
      columns = row.slice(*(Session.members - %i[bookings version whole_place covered]).select { row.has_attribute?(_1) }).symbolize_keys
      Session.new(**columns, **PlaceFacts.of(row), bookings: loaded.bookings.fetch(row.id), version: loaded.versions.fetch(row.id))
    end

    def minutes(time) = (time.hour * 60) + time.min
  end
end
