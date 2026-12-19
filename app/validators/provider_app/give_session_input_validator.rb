module ProviderApp
  # The request to give a session to another coach. An unreadable coach id is refused later, as a coach nobody knows.
  class GiveSessionInputValidator
    MAX_NOTE = 300
    Input = Data.define(:session_id, :coach_id, :note)

    def self.call!(session_id:, coach_id:, note: nil)
      note = CoachApp::Input.clean_text(note.to_s).strip.presence
      raise ApiError.new(400, "note too long") if note && note.length > MAX_NOTE

      Input.new(session_id: session_id, coach_id: coach_id.to_s, note: note)
    end
  end
end
