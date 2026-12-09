module ProviderApp
  class StaffController < BaseController
    def index
      authorize!("staff.manage")
      users = current_provider.gym_users.current.includes(user_branch_roles: :role)
      render_success({ staff: users.map { ProviderApp::GymUserJson.call(_1) } })
    end
  end
end
