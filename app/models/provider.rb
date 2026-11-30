# The `providers` table is owned by CoachNa_training_api (the gym app backend) and shared here so
# the admin can approve gyms and set commission. Status lifecycle mirrors Coach.
class Provider < ApplicationRecord
  STATUSES = %w[incomplete pending_review approved rejected suspended deactivated].freeze

  has_many :provider_status_changes

  scope :for_status, ->(status) { where(status: status) if status.present? }
  scope :search, ->(query) {
    where("name ILIKE :q OR phone ILIKE :q OR email ILIKE :q", q: "%#{query}%") if query.present?
  }
end
