module ProviderApp
  # The answer after a session was given to another coach: the session as it is now, and who was told.
  class SessionChangeResponseDto
    HOLDING = %w[booked pending_payment].freeze

    # `result`: what GiveSessionOrchestrator returned.
    def initialize(result) = @result = result

    def as_json(*)
      session = @result.session
      in_it = session.bookings.select { HOLDING.include?(_1.status) }.sort_by { [ _1.created_at, _1.id ] }
      { session: SessionRowDto.call(session, @result.owner), notified: @result.notified,
        clients: in_it.map { { id: _1.id, name: Attendee.first_name(_1), moved: true } } }
    end
  end
end
