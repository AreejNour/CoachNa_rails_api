module ProviderApp
  # Whether the person may mark this session as finished, from what was loaded: an open session that has started, and they are
  # its coach or the owner (a private coach is the owner). CoachNa's admins may finish any. Already finished is not refused: the
  # orchestrator answers with the session as it is.
  class FinishSessionRulesValidator
    def self.call!(finish) = new(finish).call!

    # `finish`: a FinishSessionDto.
    def initialize(finish) = @finish = finish

    def call!
      refuse!(404, "not found") unless @finish.session
      refuse!(403, "forbidden") unless @finish.admin? || @finish.owner? || @finish.runs_it?
      refuse!(409, "session not open") unless @finish.open?
      refuse!(409, "session not started") unless @finish.started?
    end

    private

    def refuse!(status, message) = raise(ApiError.new(status, message))
  end
end
