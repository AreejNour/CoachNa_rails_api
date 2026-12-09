module ProviderApp
  class StaffController < BaseController
    def index
      authorize!("staff.manage")
      # The owner plus members who can sign in: invited coaches don't run sessions until they activate.
      users = current_provider.gym_users.current.where("is_owner OR status = 'active'").includes(user_branch_roles: :role)
      render_success({ staff: users.map { ProviderApp::GymUserJson.call(_1) } })
    end
  end
end
