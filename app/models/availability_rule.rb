class AvailabilityRule < ApplicationRecord
  belongs_to :provider
  belongs_to :branch
  belongs_to :coach, class_name: "GymUser", optional: true

  has_many :session_slots, foreign_key: :rule_id, dependent: :destroy

  KINDS = %w[private group].freeze
  AUDIENCES = %w[mixed women men kids].freeze

  validates :audience, inclusion: { in: AUDIENCES }
end
