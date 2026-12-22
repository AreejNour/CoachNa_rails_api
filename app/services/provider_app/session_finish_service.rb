module ProviderApp
  # What marking a session as finished changes, and who is asked about it. The coaches_api worker's auto-finish
  # (training/finish-sweep.ts) asks in the same words.
  class SessionFinishService
    # `by`: 'coach', 'owner' or 'admin'. `notices`: one per client to ask.
    Finish = Data.define(:by, :notices)
    # `to`: { type: "client", id: }.
    Notice = Data.define(:to, :type, :title, :body, :data)

    TYPE = "session_finished".freeze
    TITLE = { ar: "كيف كانت حصتك؟", en: "How was your session?" }.freeze

    # The words of the question, with the first name of who ran it.
    def self.body(first) = { ar: "انتهت حصتك مع #{first}. هل حضرت؟ أخبرنا كيف كانت.", en: "Your session with #{first} is finished. Did you attend? Tell us how it went." }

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

      first = @finish.who.to_s.strip.split.first
      @finish.places.reject { _1.coming == "no" }.group_by(&:client_id).map do |client_id, mine|
        Notice.new(to: { type: "client", id: client_id }, type: TYPE, title: TITLE, body: self.class.body(first),
                   data: { screen: "training_bookings", bookingId: mine.first.id })
      end
    end
  end
end
