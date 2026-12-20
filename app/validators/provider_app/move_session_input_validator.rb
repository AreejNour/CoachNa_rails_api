module ProviderApp
  # The request to move a session, or to ask who could come to a new time. An unreadable coach or branch id is refused later,
  # as one nobody knows.
  class MoveSessionInputValidator
    MAX_NOTE = 300
    # `coach_id`, `branch_id`: nil keeps the session's own.
    Input = Data.define(:session_id, :starts_at, :coach_id, :branch_id, :note)

    def self.call!(session_id:, starts_at:, coach_id: nil, branch_id: nil, note: nil)
      note = CoachApp::Input.clean_text(note.to_s).strip.presence
      raise ApiError.new(400, "note too long") if note && note.length > MAX_NOTE

      Input.new(session_id: session_id, starts_at: time(starts_at.to_s), coach_id: coach_id.presence&.to_s, branch_id: branch_id.presence&.to_s, note: note)
    end

    # An ISO 8601 time that says its zone.
    def self.time(value)
      raise ArgumentError unless value.match?(/(Z|[+-]\d\d:\d\d)\z/i)

      Time.iso8601(value).in_time_zone
    rescue ArgumentError
      raise ApiError.new(400, "invalid time")
    end
    private_class_method :time
  end
end
