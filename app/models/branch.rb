class Branch < ApplicationRecord
  STATUSES = %w[active hidden].freeze

  belongs_to :provider

  scope :active, -> { where(status: "active") }

  validates :name, presence: true
  validates :status, inclusion: { in: STATUSES }
end
