module ProviderApp
  # A4: whether the coach may be added from that session, from what NewCoachContext loaded. Whether the session can still be given
  # away is GiveSessionRulesValidator's, after the coach is saved.
  class NewCoachRulesValidator
    def self.call!(loaded)
      raise ApiError.new(404, "not found") unless loaded
      # The academy's own member is named; anyone else's stays private.
      raise ApiError.new(409, "This phone already belongs to #{loaded.member_name}.") if loaded.member_name
      raise ApiError.new(409, "phone already registered") if loaded.taken
    end
  end
end
