module ProviderApp
  # What the services decided, as rows with the tables' own columns.
  class WeeklyTimesMapper
    # `delete_*` and `update_*` rows carry `version`, see WeeklyTimesContext. `loaded_session_ids`: the sessions we knew of
    # in weekly times that go or change.
    # `place`: A4, the academy-wide save: { provider_id:, branch_ids: } the open branches it copied the timetable to (the writer
    # locks the academy and checks they are still the open ones); nil for one branch's save.
    Rows = Data.define(:now, :branch, :delete_times, :delete_sessions, :update_sessions, :update_times, :insert_times, :insert_sessions, :loaded_session_ids, :place) do
      def initialize(place: nil, **) = super
    end

    def self.call(...) = new(...).call

    def initialize(week, times, sessions) = (@week, @times, @sessions = week, times, sessions)

    # A4: the academy-wide save locks the academy and checks the open branches (WeeklyTimesWriter#lock_place).
    # A4 review: a new session length goes to every open branch (`branch` then names them all: `ids`).
    def self.academy_wide(week, times, sessions)
      minutes = times.branch_minutes && { ids: week.active_branch_ids, session_minutes: times.branch_minutes }
      new(week, times.with(branch_minutes: nil), sessions).call
        .with(branch: minutes, place: { provider_id: week.provider.id, branch_ids: week.active_branch_ids, schedule_by: week.provider.schedule_by })
    end

    def call
      touched = (@times.deleted + @times.changed).to_set(&:id)
      Rows.new(
        now: @week.now, branch: @times.branch_minutes && { id: @week.branch.id, session_minutes: @times.branch_minutes },
        delete_times: @times.deleted.map { read(_1) }, delete_sessions: @sessions.deleted.map { read(_1) },
        update_sessions: @sessions.changed.map { read(_1).merge(session_row(_1)) }, update_times: @times.changed.map { read(_1).merge(time_row(_1)) },
        insert_times: @times.added.map { time_row(_1).merge(id: _1.id, provider_id: provider_id, **stamps) },
        insert_sessions: @sessions.added.map do |session|
          session_row(session).merge(id: session.id, provider_id: provider_id, starts_at: session.starts_at, booked_count: 0, **stamps)
        end,
        loaded_session_ids: @week.sessions.select { touched.include?(_1.rule_id) }.map(&:id)
      )
    end

    private

    def read(row) = { id: row.id, version: row.version }

    # What a save can change.
    def time_row(time)
      { **time.to_h.slice(:branch_id, :coach_id, :kind, :weekday, :capacity, :member_seats, :audience, :sport_id, :published, :note, :timetable_id), **PlaceFacts.row(time),
        start_time: clock(time.from), end_time: clock(time.to), **open_time_row(time), **set_row(time) }
    end

    # Sets: the set a time is a session of, and its place there (both nil for a time with one session); once migration 0136 is in.
    def set_row(time) = { set_id: time.set_id, set_place: time.set_place }

    def session_row(session)
      session.to_h.slice(:branch_id, :coach_id, :rule_id, :rule_starts_at, :kind, :ends_at, :capacity, :status, :cancelled_at, :closed_at, :audience, :sport_id)
             .merge(PlaceFacts.row(session), **open_session_row(session))
    end

    # C: what the time allows (a fixed time one kind and one audience), and each session's place and
    # whether it is decided (decided_at nil while undecided; a decided one keeps its moment, a new one is decided now).
    def open_time_row(time)
      { kinds: time.kinds, audiences: time.audiences, at_once: 1, group_size: time.group_size } # sets: at_once is always 1 now
    end

    def open_session_row(session)
      { place: session.place, decided_at: (session.decided_at || @week.now unless session.kind.nil?) }
    end

    def clock(minutes) = format("%02d:%02d", minutes / 60, minutes % 60)
    def provider_id = @week.provider.id
    def stamps = { created_at: @week.now, updated_at: @week.now } # the tables may have no defaults
  end
end
