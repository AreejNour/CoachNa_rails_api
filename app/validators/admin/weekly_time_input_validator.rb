module Admin
  # The form of one weekly time. Only what the form itself says; whether it may be saved is for WeeklyTimeRulesValidator. Every
  # refusal is a 400 "validation failed" that names its field.
  class WeeklyTimeInputValidator
    include FormNumbers

    NOTE_MAX = 280
    CAPACITY_MAX = 1000
    WEEKDAYS = (0..6)
    # `from`, `to`: minutes of the day. `member_seats`, `audience` and `sport` (a key) are nil when the form doesn't send them, which
    # keeps what the time has. `capacity`: the seats clients can book. `whole_place`, `covered` (D1, ProviderApp::PlaceFacts): nil keeps
    # what the time has too; the audience choice "women_pool" is women with the whole place.
    # C: `choices`, a ProviderApp::WeeklyTimesDto::Choices when the form's open part says the time is open or runs several at once;
    # :fixed when it says neither; nil when the form has no open part (before migration 0134), which keeps what the time has.
    # Sets (plan 2026-12-24, S-Q5): `set_id`, the time (set) a session is added to or belongs to, nil otherwise; `set_with`, the
    # ids of that set's other sessions as the page listed them; `decide_later`, the session has no coach yet (academy chooses).
    Input = Data.define(:branch_id, :coach_id, :kind, :weekday, :from, :to, :capacity, :member_seats, :note, :published, :audience, :sport, :whole_place, :covered, :choices,
                        :set_id, :set_with, :decide_later) do
      def initialize(choices: nil, set_id: nil, set_with: [], decide_later: false, **) = super
      def group? = kind == "group"
    end

    DECIDE_LATER = "later".freeze
    UUID = /\A\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\z/

    # `academy`: only there the form chooses a coach; nobody is the owner. The sport stays its key, checked for its form only (no
    # database, CLAUDE.md 3.2): ProviderApp::WeeklyTimesDto#sport_id_of! turns it into an id; an unknown key is a 400 there.
    def self.call!(form, academy:) = new(form, academy).call!

    def initialize(form, academy) = (@form, @academy = form, academy)

    def call!
      kind = one_of(AvailabilityRule::KINDS, @form[:kind].to_s, :kind)
      weekday = integer(@form[:weekday])
      invalid!(:weekday) unless weekday.is_a?(Integer) && WEEKDAYS.cover?(weekday)
      from = minutes(@form[:start_time]) || invalid!(:start_time)
      to = minutes(@form[:end_time])
      invalid!(:end_time) unless to && from < to
      capacity, member_seats = kind == "group" ? seats : [ nil, nil ]
      asked = @form[:audience].presence
      whole_place = asked == WOMEN_POOL unless asked.nil?
      audience = asked && (whole_place ? "women" : one_of(AvailabilityRule::AUDIENCES, asked, :audience))
      sport = @form[:sport].presence&.then { _1.match?(ProviderApp::WeeklyTimesInputValidator::SPORT_KEY) ? _1 : invalid!(:sport) }

      set_id, set_with = set_part
      later = @academy && set_id && @form[:coach_id].to_s == DECIDE_LATER
      Input.new(branch_id: @form[:branch_id].to_s.downcase, coach_id: (@form[:coach_id].presence&.downcase if @academy && !later), kind: kind, weekday: weekday, from: from, to: to,
                capacity: capacity, member_seats: member_seats, note: note, published: @form[:published] == "1", audience: audience, sport: sport,
                whole_place: whole_place, covered: covered(sport), choices: choices(kind, audience, whole_place, capacity, member_seats),
                set_id: set_id, set_with: set_with, decide_later: later || false)
    end

    # Sets: the set a session is added to or belongs to, and its other sessions as the page listed them.
    def set_part
      return [ nil, [] ] if @form[:set_id].blank?

      ids = [ @form[:set_id], *Array(@form[:set_with]) ].map { _1.to_s.downcase }
      invalid!(:set_id) unless ids.all? { _1.match?(UUID) } && ids.size <= ProviderApp::WeeklyTimesInputValidator::SESSIONS.max
      [ ids.first, ids.drop(1).uniq ]
    end

    # C: "Client chooses" (private or group), several audiences ticked ("First booking decides"). Member seats only on a group-only
    # time; a women-only pool is never open on who it is for. Sets: several sessions at once are a set now (made in the coach app),
    # so `at_once` is 1; the form sends it to say it has the open part.
    def choices(kind, audience, whole_place, capacity, member_seats)
      return unless @form.key?(:at_once)

      at_once = integer(@form[:at_once])
      invalid!(:at_once) unless at_once == 1
      kinds = @form[:client_chooses].to_s == "1" ? ProviderApp::OpenTimes::KINDS : [ kind ]
      ticked = Array(@form[:open_audiences]).map(&:to_s).compact_blank
      invalid!(:audience) unless ticked.all? { AvailabilityRule::AUDIENCES.include?(_1) }
      audiences = ticked.size > 1 ? AvailabilityRule::AUDIENCES.select { ticked.include?(_1) } : [ audience ].compact
      invalid!(:audience) if whole_place && audiences.size > 1
      invalid!(:member_seats) if member_seats.to_i.positive? && kinds != [ "group" ]
      choices = ProviderApp::WeeklyTimesDto::Choices.new(kinds: kinds, audiences: audiences, at_once: at_once,
                                                         group_size: (capacity.to_i + member_seats.to_i if kinds.include?("group")))
      return :fixed if audiences.size <= 1 && kinds.size == 1 && at_once == 1
      invalid!(:capacity) if kinds.include?("group") && choices.group_size.to_i < 1
      invalid!(:audience) if audiences.empty?
      choices
    end

    # The form's choice for a women-only time with the whole place (a "Women-only pool").
    WOMEN_POOL = "women_pool".freeze

    private

    # A checkbox: "1" or "0"; not sent keeps. Refused on a sport chosen that isn't swimming.
    def covered(sport)
      return if @form[:covered].nil?

      covered = @form[:covered].to_s == "1"
      if covered && sport && sport != ProviderApp::PlaceFacts::SWIMMING
        error = ApiError.new(400, ProviderApp::PlaceFacts::COVERED_NOT_SWIMMING)
        error.field = :covered
        raise error
      end
      covered
    end

    # No seat for clients only when the coach's own members fill the group.
    def seats
      capacity, members = integer(@form[:capacity]), (integer(@form[:member_seats]) if @form[:member_seats].present?)
      invalid!(:member_seats) unless members.nil? || (members.is_a?(Integer) && members >= 0)
      least = members.to_i.positive? ? 0 : 1
      invalid!(:capacity) unless capacity.is_a?(Integer) && capacity >= least && capacity + members.to_i <= CAPACITY_MAX
      [ capacity, members ]
    end

    def note
      note = @form[:note].to_s.strip
      invalid!(:note) if note.length > NOTE_MAX
      note.presence
    end

    # "HH:MM" as minutes of the day, else nil. <input type="time"> may send HH:MM:SS.
    def minutes(raw)
      text = raw.to_s.strip
      text = text[0, 5] if text.match?(/\A\d\d:\d\d:\d\d\z/)
      return unless text.match?(ProviderApp::ProfileFieldParams::TIME)

      hours, minutes = text.split(":").map(&:to_i)
      (hours * 60) + minutes
    end

    def one_of(allowed, value, field) = allowed.include?(value) ? value : invalid!(field)
    def invalid!(field) = CoachApp::Input.invalid!(field)
  end
end
