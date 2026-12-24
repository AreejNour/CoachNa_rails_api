module ProviderApp
  # The gym user (owner or staff member) as the API shows it.
  # Fields are listed one by one so the password hash can never reach a response by accident.
  module GymUserJson
    def self.call(user)
      {
        id: user.id,
        name: user.name,
        phone: user.phone,
        email: user.email,
        isOwner: user.is_owner,
        status: user.status,
        appAccess: user.app_access?,
        sports: user.sport_keys,
        coaches: user.coaches,
        roles: user.user_branch_roles.map { |ubr|
          { roleId: ubr.role_id, roleName: ubr.role.name, branchId: ubr.branch_id }
        },
        **CoachDetails.json(user)
      }
    end
  end
end
