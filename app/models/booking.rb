# The `bookings` table is owned by the Node API (clients book session slots). Rails only reads it,
# for GET /provider/sessions. Left writable so tests can create rows, same as `TrainingReview`.
class Booking < ApplicationRecord
  belongs_to :client
  belongs_to :provider
  belongs_to :slot, class_name: "SessionSlot"

  scope :active, -> { where(status: "booked") }
end
