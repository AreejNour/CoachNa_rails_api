module ProviderApp
  # What the services decided, as rows with the tables' own columns.
  class WeeklyTimesMapper
    # `delete_*` and `update_*` rows carry `version`, see WeeklyTimesContext. `loaded_session_ids`: the sessions we knew of
    # in weekly times that go or change.
    Rows = Data.define(:now, :branch, :delete_times, :delete_sessions, :update_sessions, :update_times, :insert_times, :insert_sessions, :loaded_session_ids)

    def self.call(...) = new(...).call

    def initialize(week, times, sessions) = (@week, @times, @sessions = week, times, sessions)

    def call
      touched = (@times.deleted + @times.changed).to_set(&:id)
      Rows.new(
        now: @week.now, branch: @times.branch_minutes && { id: @week.branch.id, session_minutes: @times.branch_minutes },
        delete_times: @times.deleted.map { read(_1) }, delete_sessions: @sessions.deleted.map { read(_1) },
        update_sessions: @sessions.changed.map { read(_1).merge(session_row(_1)) }, update_times: @times.changed.map { read(_1).merge(time_row(_1)) },
        insert_times: @times.added.map { time_row(_1).merge(id: _1.id, provider_id: provider_id, kind: _1.kind, **stamps) },
        insert_sessions: @sessions.added.map do |session|
          session_row(session).merge(id: session.id, provider_id: provider_id, kind: session.kind, starts_at: session.starts_at, booked_count: 0, **stamps)
        end,
        loaded_session_ids: @week.sessions.select { touched.include?(_1.rule_id) }.map(&:id)
      )
    end

    private

    def read(row) = { id: row.id, version: row.version }

    # What a save can change.
    def time_row(time)
      { **time.to_h.slice(:branch_id, :coach_id, :weekday, :capacity, :member_seats, :audience, :sport, :published, :note), start_time: clock(time.from), end_time: clock(time.to) }
    end

    def session_row(session)
      session.to_h.slice(:branch_id, :coach_id, :rule_id, :rule_starts_at, :ends_at, :capacity, :status, :cancelled_at, :closed_at, :audience, :sport)
    end

    def clock(minutes) = format("%02d:%02d", minutes / 60, minutes % 60)
    def provider_id = @week.provider.id
    def stamps = { created_at: @week.now, updated_at: @week.now } # the tables may have no defaults
  end
end
