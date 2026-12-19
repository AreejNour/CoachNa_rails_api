module ProviderApp
  # One session about to be given to another coach.
  class SessionChangeDto
    # A client in the session, told once however many places they have. `booking_id`: their first booked one, or nil.
    Person = Data.define(:client, :booking_id)

    attr_reader :provider, :now

    # `context`: what SessionChangeContext found.
    def initialize(context, provider:, now:) = (@context, @provider, @now = context, provider, now)

    delegate :session, :version, :owner, :coach, :new_coach, :new_coach_version, to: :@context

    def new_coach_takes_clients? = @context.takes_clients
    def held? = @context.bookings.any?

    def people
      @people ||= @context.bookings.group_by(&:client_id).values.map do |mine|
        Person.new(client: mine.first.client, booking_id: mine.find { _1.status == "booked" }&.id)
      end
    end

    # What the new coach already has at that hour: any group, and a private session somebody holds. The rest are empty private
    # times, free to take.
    def clashes = split.first
    def empty_times = split.last

    private

    def split = @split ||= @context.at_that_hour.partition { _1.kind == "group" || _1.booked_count.positive? }
  end
end
