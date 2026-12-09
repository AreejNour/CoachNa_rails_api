# The `gym_reviews` table is owned by the Node API (clients review gyms they subscribed to).
# Rails only reads it, for the provider's own reviews screen.
class GymReview < ApplicationRecord
  belongs_to :client
  belongs_to :provider
end
