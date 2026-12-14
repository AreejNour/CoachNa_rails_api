# The `training_reviews` table is owned by the Node API (clients review trainers/academies they booked).
# Rails only reads it, for the provider's own reviews screen.
class TrainingReview < ApplicationRecord
  belongs_to :client
  belongs_to :provider
  # The academy coach it is about; nil for a private coach (the provider is the coach).
  belongs_to :coach, class_name: "GymUser", optional: true
end
