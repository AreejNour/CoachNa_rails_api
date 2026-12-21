module Admin
  # The form of one weekly time. Only what the form itself says; whether it may be saved is for WeeklyTimeRulesValidator. Every
  # refusal is a 400 "validation failed" that names its field.
  class WeeklyTimeInputValidator
    include FormNumbers

    NOTE_MAX = 280
    CAPACITY_MAX = 1000
    WEEKDAYS = (0..6)
    # `from`, `to`: minutes of the day. `member_seats`, `audience` and `sport` (a key) are nil when the form doesn't send them, which
    # keeps what the time has. `capacity`: the seats clients can book.
    Input = Data.define(:branch_id, :coach_id, :kind, :weekday, :from, :to, :capacity, :member_seats, :note, :published, :audience, :sport) do
      def group? = kind == "group"
    end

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

      Input.new(branch_id: @form[:branch_id].to_s.downcase, coach_id: (@form[:coach_id].presence&.downcase if @academy), kind: kind, weekday: weekday, from: from, to: to,
                capacity: capacity, member_seats: member_seats, note: note, published: @form[:published] == "1",
                audience: @form[:audience].presence&.then { one_of(AvailabilityRule::AUDIENCES, _1, :audience) },
                sport: @form[:sport].presence&.then { _1.match?(ProviderApp::WeeklyTimesInputValidator::SPORT_KEY) ? _1 : invalid!(:sport) })
    end

    private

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
