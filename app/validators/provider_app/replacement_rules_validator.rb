module ProviderApp
  # Who may answer: the request of this place (else 404), whose session they can see (the owner always; at a gym nobody else;
  # anyone else only their own sessions, else 404), and only a client's request may be accepted (else 403). As
  # Replacement.answer checks.
  module ReplacementRulesValidator
    module_function

    def call!(loaded, gym_user)
      raise ApiError.new(404, "not found") unless loaded
      raise ApiError.new(404, "not found") unless gym_user.is_owner || (loaded.provider[:kind] != "gym" && loaded.session["coach_id"] == gym_user.id)
      raise ApiError.new(403, "not allowed") unless loaded.request["requested_by_type"] == "client"
    end
  end
end
