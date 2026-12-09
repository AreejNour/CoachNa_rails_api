# The `training_reviews` table is owned by the Node API (clients review trainers/academies they booked).
# Rails only reads it, for the provider's own reviews screen.
class TrainingReview < ApplicationRecord
  belongs_to :client
  belongs_to :provider
end
