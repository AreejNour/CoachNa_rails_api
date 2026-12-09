class SessionSlot < ApplicationRecord
  belongs_to :provider
  belongs_to :branch
  belongs_to :coach, class_name: "GymUser", optional: true
  belongs_to :rule, class_name: "AvailabilityRule", optional: true
  has_many :bookings, foreign_key: :slot_id

  STATUSES = %w[open cancelled].freeze
  AUDIENCES = %w[mixed women men kids].freeze

  validates :audience, inclusion: { in: AUDIENCES }

  scope :open,     -> { where(status: "open") }
  scope :upcoming, -> { where("starts_at >= ?", Time.current) }
end
