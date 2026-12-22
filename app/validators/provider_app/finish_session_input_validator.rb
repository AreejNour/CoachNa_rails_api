module ProviderApp
  # The request to mark a session as finished: only the session's id, from the path.
  class FinishSessionInputValidator
    Input = Data.define(:session_id)

    def self.call!(session_id:)
      raise ApiError.new(404, "not found") unless session_id.is_a?(String) && session_id.match?(ApplicationContext::UUID)

      Input.new(session_id: session_id)
    end
  end
end
