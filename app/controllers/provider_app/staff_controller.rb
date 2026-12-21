module ProviderApp
  class StaffController < BaseController
    def index
      authorize!("staff.manage")
      users = staff_scope.includes({ user_branch_roles: :role }, { coach_sports: :sport })
      render_success({ staff: users.map { ProviderApp::GymUserJson.call(_1) } })
    end

    private

    # Who sessions can be planned for. An academy plans for its coaching members, invited ones
    # included (the owner only with "I also coach"); others keep the owner plus active members.
    def staff_scope
      members = current_provider.gym_users
      return members.coaching.order(is_owner: :desc, created_at: :asc) if current_provider.kind == "academy"

      members.current.where("is_owner OR status = 'active'")
    end
  end
end
