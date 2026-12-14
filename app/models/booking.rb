# The `bookings` table is owned by the Node API (clients book session slots). Rails reads it for
# GET /provider/sessions, and writes the client's `coming` answer (reset on reschedule) and the attendance
# marks admins make. Left writable so tests can create rows, same as `TrainingReview`.
class Booking < ApplicationRecord
  belongs_to :client
  belongs_to :child, class_name: "ClientChild", optional: true # nil = the client themself
  belongs_to :provider
  belongs_to :slot, class_name: "SessionSlot"
  # The booking the client chose instead, after the coach changed this session (written by the Node API).
  has_one :switched_to, class_name: "Booking", foreign_key: :switched_from, inverse_of: false
  has_many :replacement_requests, -> { order(:created_at) }, class_name: "SessionReplacementRequest", inverse_of: :booking

  scope :active, -> { where(status: "booked") }
end
