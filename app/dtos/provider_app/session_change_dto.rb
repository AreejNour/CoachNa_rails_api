module ProviderApp
  # One session about to be given to another coach, or moved to another time.
  class SessionChangeDto
    # A client in the session, told once however many places they have. `booking_id`: their first booked one, or nil.
    Person = Data.define(:client, :booking_id)

    attr_reader :provider, :now

    # `context`: what SessionChangeContext found.
    def initialize(context, provider:, now:) = (@context, @provider, @now = context, provider, now)

    delegate :session, :version, :owner, :coach, :new_coach, :new_branch, :same_weekly_start, :starts_at, :ends_at, :places, to: :@context

    def gym? = @provider.kind == "gym"
    def new_coach_takes_clients? = @context.takes_clients
    # The new coach's own sports (coach_sports), as loaded.
    def new_coach_sport_ids = @context.new_coach_sport_ids
    def held? = places.any?

    # Only when it changes: the coach or the branch it goes to.
    def other_coach = (new_coach if new_coach && new_coach.id != coach&.id)
    def other_branch = (new_branch if new_branch && new_branch.id != session.branch_id)

    # Whoever will run it, with the version of their row.
    def runner = new_coach || coach
    def runner_version = new_coach ? @context.new_coach_version : @context.coach_version

    # As loaded for giving it away, by client.
    def people
      @people ||= places.map(&:booking).group_by(&:client_id).values.map do |mine|
        Person.new(client: mine.first.client, booking_id: mine.find { _1.status == "booked" }&.id)
      end
    end

    # What its coach already has at that hour: any group, and a private session somebody holds. The rest are empty private
    # times, free to take. In a gym every open session takes its hour.
    def clashes = split.first
    def empty_times = split.last

    # The session before it moved, as the client's app keeps showing it to whoever left it.
    def was
      { startsAt: session.starts_at.iso8601, endsAt: session.ends_at.iso8601, branchId: session.branch_id, branchName: session.branch.name, coachName: coach&.name }
    end

    private

    def split = @split ||= @context.at_that_hour.partition { gym? || _1.kind == "group" || _1.booked_count.positive? }
  end
end
