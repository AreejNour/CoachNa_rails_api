module ProviderApp
  # C: the request to open a session again: only the session's id, from the path.
  class ReopenSessionInputValidator
    Input = Data.define(:session_id)

    def self.call!(session_id:)
      raise ApiError.new(404, "not found") unless session_id.is_a?(String) && session_id.match?(ApplicationContext::UUID)

      Input.new(session_id: session_id)
    end
  end
end
