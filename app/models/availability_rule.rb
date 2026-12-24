class AvailabilityRule < ApplicationRecord
  belongs_to :provider
  belongs_to :branch
  belongs_to :coach, class_name: "GymUser", optional: true
  # NULL: not known, goes with every sport. The apps get the key.
  belongs_to :sport, optional: true
  def sport_key = sport&.key

  has_many :session_slots, foreign_key: :rule_id, dependent: :nullify

  KINDS = %w[private group].freeze
  AUDIENCES = %w[mixed women men kids].freeze

  validates :audience, inclusion: { in: AUDIENCES }

  # C (migration 0134): the first booking of each session decides it, when the time allows more than one kind or audience.
  def open? = has_attribute?(:kinds) && !kinds.nil? && (kinds.size > 1 || audiences.size > 1)
end
