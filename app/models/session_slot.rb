class SessionSlot < ApplicationRecord
  belongs_to :provider
  belongs_to :branch
  belongs_to :coach, class_name: "GymUser", optional: true
  belongs_to :rule, class_name: "AvailabilityRule", optional: true

  STATUSES = %w[open cancelled].freeze

  scope :open,     -> { where(status: "open") }
  scope :upcoming, -> { where("starts_at >= ?", Time.current) }
end
