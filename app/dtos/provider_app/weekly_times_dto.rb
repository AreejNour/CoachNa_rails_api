module ProviderApp
  # What was loaded, by name: the coach, their weekly times as they are now, and their coming sessions.
  class WeeklyTimesDto
    # `from` and `to` are minutes of the day. `version`: see WeeklyTimesContext; nil for a new one.
    WeeklyTime = Data.define(:id, :branch_id, :coach_id, :kind, :weekday, :from, :to, :capacity, :member_seats, :audience, :sport_id, :published, :note, :version) do
      def initialize(capacity: nil, member_seats: 0, sport_id: nil, note: nil, version: nil, **) = super

      def group? = kind == "group"
      def private? = kind == "private"
      def start_time = Time.utc(2000, 1, 1, from / 60, from % 60)
      def end_time = Time.utc(2000, 1, 1, to / 60, to % 60)
      def seconds = (to - from) * 60
      def same_hour?(other) = weekday == other.weekday && from < other.to && other.from < to
    end

    Session = Data.define(:id, :branch_id, :coach_id, :rule_id, :rule_starts_at, :kind, :starts_at, :ends_at, :capacity, :booked_count, :status, :cancelled_at,
                          :closed_at, :audience, :sport_id, :rescheduled_at, :coach_changed_at, :bookings, :version) do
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
      @coach = loaded.members.find { _1.id == @coach_id }
      @assigned_ids, @roles = loaded.assigned_ids, loaded.roles
      @coach_sports, @place_sport_ids, @sport_keys = loaded.coach_sports, loaded.place_sports, loaded.sport_keys
      @times = loaded.times.map { weekly_time(_1, loaded.versions) }
      @sessions = loaded.sessions.map { session(_1, loaded) }
    end

    def gym? = provider.kind == "gym"
    def academy? = provider.kind == "academy"

    # The owner is both no coach at all and their own id.
    def coach_ids = @coach_ids ||= @coach_id.nil? || @coach_id == owner&.id ? [ nil, owner&.id ].uniq : [ @coach_id ]
    def coach_is_owner? = coach_ids.include?(nil)
    def of_coach?(row) = coach_ids.include?(row.coach_id)

    def branch_of(time) = @branches[time.branch_id]

    # The id of a sport key from the request, from the sports the context read (no query). Nil for none; an unknown key is a
    # 400 on `sport`, as the input check gives.
    def sport_id_of!(key)
      return nil if key.nil?

      (@sport_ids_by_key ||= @sport_keys.invert).fetch(key) { CoachApp::Input.invalid!(:sport) }
    end

    # A loaded member's own sport ids (coach_sports), in position order.
    def sport_ids_of(member) = @coach_sports.fetch(member.id, [])

    def coach_works_here?
      member = coach || (owner unless owner&.status == "removed")
      !member.nil? && @assigned_ids.include?(member.id)
    end

    def allows?(permission, branch_id)
      @user.is_owner || @roles.any? { _1["branch_id"] == branch_id && _1["permissions"].include?(permission) }
    end

    private

    def weekly_time(row, versions)
      WeeklyTime.new(**row.slice(:id, :branch_id, :coach_id, :kind, :weekday, :capacity, :member_seats, :audience, :sport_id, :published, :note).symbolize_keys,
                     from: minutes(row.start_time), to: minutes(row.end_time), version: versions.fetch(row.id))
    end

    def session(row, loaded)
      columns = row.slice(*Session.members - %i[bookings version]).symbolize_keys
      Session.new(**columns, bookings: loaded.bookings.fetch(row.id), version: loaded.versions.fetch(row.id))
    end

    def minutes(time) = (time.hour * 60) + time.min
  end
end
