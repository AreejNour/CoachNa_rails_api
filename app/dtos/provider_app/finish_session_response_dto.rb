module ProviderApp
  # The answer after a session was marked finished: the session as it is now, and how many clients were asked.
  class FinishSessionResponseDto
    # `result`: what FinishSessionOrchestrator returned.
    def initialize(result) = @result = result

    def as_json(*) = { session: SessionRowDto.call(@result.session, @result.owner), notified: @result.notified }
  end
end
