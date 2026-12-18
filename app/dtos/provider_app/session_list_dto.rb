module ProviderApp
  # The answer of the sessions list.
  class SessionListDto
    # `loaded`: what SessionListContext found.
    def initialize(loaded) = @loaded = loaded

    def as_json(*) = { sessions: @loaded.sessions.map { SessionRowDto.call(_1, @loaded.owner) } }
  end
end
