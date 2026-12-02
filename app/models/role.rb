# The `roles` table is owned by CoachNa_training_api (the gym app backend) and shared here so the
# admin can inspect a gym's role configuration. Read-only — no cross-domain FK constraints.
class Role < ApplicationRecord
  belongs_to :provider
  has_many :user_branch_roles
end
