module ProviderApp
  # The refusals AcademyCoaches.remove! makes before anything changes, in its order: the owner can't be removed; nor a coach
  # somebody booked ahead (409 with `count`). "Sport in use" needs the decision itself (CoachRemovalService).
  module RemoveCoachRulesValidator
    module_function

    def call!(loaded, service)
      raise ApiError.new(404, "not found") unless loaded
      raise ApiError.new(409, "cannot remove the owner") if loaded.coach["is_owner"]

      booked = service.booked_ahead
      raise ApiError.new(409, "coach has booked sessions", count: booked) if booked.positive?
    end
  end
end
