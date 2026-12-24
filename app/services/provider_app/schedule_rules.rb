module ProviderApp
  # Academies only: a coach may only get sessions at branches they are assigned to. No coach (nil) is nobody yet (A4: the academy
  # will choose), at any of its branches; the owner's own carry the owner's id. Weekly times are saved
  # in layers: SaveWeeklyTimesOrchestrator (the coach app) and Admin::ChangeWeeklyTimeOrchestrator (the admin panel).
  module ScheduleRules
    module_function

    def require_assigned!(provider, coach_id, branch_id)
      return unless provider.kind == "academy" && coach_id

      member = provider.gym_users.find_by(id: coach_id)
      return if ProviderApp::CoachBranches.assigned?(member, branch_id, provider: provider)

      raise ApiError.new(409, "coach not at this branch")
    end
  end
end
