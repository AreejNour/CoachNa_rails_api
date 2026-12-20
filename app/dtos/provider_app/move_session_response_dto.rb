module ProviderApp
  # The answer after a session was moved: the session as it is now, how many clients were told, and who came along.
  class MoveSessionResponseDto
    # `result`: what MoveSessionOrchestrator returned.
    def initialize(result) = @result = result

    def as_json(*)
      { session: SessionRowDto.call(@result.session, @result.owner), notified: @result.notified,
        clients: @result.people.map { { id: _1.booking.id, name: Attendee.first_name(_1.booking), moved: _1.moved? } } }
    end
  end
end
