# Which branches an academy member coaches at. Node migration 0052; Rails owns writes.
class CoachBranch < ApplicationRecord
  belongs_to :gym_user
  belongs_to :branch
end
