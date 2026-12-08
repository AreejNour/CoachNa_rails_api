class Branch < ApplicationRecord
  STATUSES = %w[active hidden].freeze
  SESSION_MINUTES = [30, 45, 60, 90].freeze

  belongs_to :provider

  scope :active, -> { where(status: "active") }

  validates :name, presence: true
  validates :status, inclusion: { in: STATUSES }
  validates :session_minutes, inclusion: { in: SESSION_MINUTES }
end
