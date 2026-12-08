# Single-entry-point permission check for provider (gym) staff.
#
#   ProviderApp::Permissions.allows?(gym_user, key, branch_id: nil) -> Boolean
#
# Decision tree:
#   1. Owner          → true unconditionally.
#   2. Unknown key    → false.
#   3. Gym-wide key   → true iff any of the user's assignments' role.permissions
#                        includes the key (branch_id ignored).
#   4. Per-branch key → branch_id required; true iff the user has an assignment
#                        AT that branch whose role.permissions includes the key.
#                        nil branch_id → false.
module ProviderApp
  class Permissions
    # @param gym_user  [GymUser]
    # @param key       [String]  one of Role::PERMISSIONS
    # @param branch_id [String, nil]
    # @return [Boolean]
    def self.allows?(gym_user, key, branch_id: nil)
      return false unless Role::PERMISSIONS.include?(key)
      return true  if gym_user.is_owner

      assignments = gym_user.user_branch_roles.includes(:role)

      if Role::GYM_WIDE.include?(key)
        assignments.any? { |ubr| ubr.role.permissions.include?(key) }
      else
        return false if branch_id.nil?

        assignments
          .select { |ubr| ubr.branch_id == branch_id }
          .any? { |ubr| ubr.role.permissions.include?(key) }
      end
    end
  end
end
