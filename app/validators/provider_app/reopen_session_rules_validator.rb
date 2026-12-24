module ProviderApp
  # C: whether the session may be opened again, from what ReopenSessionContext loaded: the owner's (an academy coach may not), a
  # session of an open weekly time, still open and not started, with nobody in it. One already undecided is not refused.
  module ReopenSessionRulesValidator
    def self.call!(loaded, by:, now:)
      raise ApiError.new(404, "not found") unless loaded
      raise ApiError.new(403, "forbidden") unless by.is_a?(GymUser) && by.is_owner
      raise ApiError.new(409, "not an open time") unless loaded.open_time
      raise ApiError.new(409, "session not open") unless loaded.status == "open"
      raise ApiError.new(409, "session started") unless loaded.starts_at > now
      raise ApiError.new(409, "session booked") if loaded.booked_count.positive?
    end
  end
end
