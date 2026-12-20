module ProviderApp
  # The answer after a session was cancelled: the session as it is now, and how many clients were told.
  class CancelSessionResponseDto
    # `result`: what CancelSessionOrchestrator returned.
    def initialize(result) = @result = result

    def as_json(*) = { session: SessionRowDto.call(@result.session, @result.owner), notified: @result.notified }
  end
end
