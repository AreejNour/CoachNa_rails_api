# The `user_branch_roles` table is owned by this app (CoachNa_rails_api; schema in db/structure.sql).
# No cross-domain FK constraints.
class UserBranchRole < ApplicationRecord
  belongs_to :gym_user
  belongs_to :role
  belongs_to :branch
end
