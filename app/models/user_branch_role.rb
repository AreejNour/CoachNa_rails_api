# The `user_branch_roles` table is owned by CoachNa_training_api (the gym app backend) and shared
# here for read-only inspection. No cross-domain FK constraints.
class UserBranchRole < ApplicationRecord
  belongs_to :gym_user
  belongs_to :role
  belongs_to :branch
end
