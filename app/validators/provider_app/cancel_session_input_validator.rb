module ProviderApp
  # The request to cancel a session.
  class CancelSessionInputValidator
    MAX_REASON = 300
    # `leaving`: it is what is left of a coach who is about to be removed.
    Input = Data.define(:session_id, :reason, :leaving)

    def self.call!(session_id:, reason: nil, leaving: false)
      reason = CoachApp::Input.clean_text(reason.to_s).strip.presence
      raise ApiError.new(400, "reason too long") if reason && reason.length > MAX_REASON

      Input.new(session_id: session_id, reason: reason, leaving: leaving)
    end
  end
end
