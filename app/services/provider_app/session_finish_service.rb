module ProviderApp
  # What marking a session as finished changes, and who is asked about it. The coaches_api worker's auto-finish
  # (training/finish-sweep.ts) asks the same way.
  class SessionFinishService
    # `by`: 'coach', 'owner' or 'admin'. `notices`: one notify request per client to ask.
    Finish = Data.define(:by, :notices)

    # "How was your session?" (Node's catalog/session-finish.ts writes it, naming who ran it when it is sent).
    TYPE = "session.finished.client".freeze

    # `finish`: a FinishSessionDto.
    def initialize(finish) = @finish = finish

    # Nil when it is finished already: nothing changes and nobody is asked again.
    def plan
      return if @finish.finished?

      Finish.new(by: by, notices: notices)
    end

    private

    # Whoever runs it is its coach, also the owner of their own sessions and a private coach.
    def by
      if @finish.admin? then "admin"
      elsif @finish.runs_it? then "coach"
      else "owner"
      end
    end

    # Every booked client except those who said they are not coming, once per parent (decision D8); never about a coach who
    # deleted their account. A tap opens their first booking in it.
    def notices
      return [] if @finish.coach_deleted?

      @finish.places.reject { _1.coming == "no" }.group_by(&:client_id).map do |client_id, mine|
        { type: TYPE, channels: %w[in_app push], to: { type: "client", id: client_id }, refs: { bookingId: mine.first.id } }
      end
    end
  end
end
