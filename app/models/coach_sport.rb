# A sport an academy coach teaches (0-5 each). Table from Node migration 0116.
class CoachSport < ApplicationRecord
  self.primary_key = %i[gym_user_id sport_id]

  belongs_to :gym_user
  belongs_to :sport
end
