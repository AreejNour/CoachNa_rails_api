# The `providers` table is owned by this app (CoachNa_rails_api: ProviderApp mobile API + admin
# approval; schema in db/structure.sql). The Node API only reads it. Status lifecycle mirrors Coach.
class Provider < ApplicationRecord
  KINDS   = %w[gym trainer academy].freeze
  STATUSES = %w[incomplete pending_review approved rejected suspended deactivated].freeze
  # Who a trainer / academy is for, declared once on the provider. Locked = anything but mixed.
  AUDIENCES        = %w[mixed women men kids].freeze
  LOCKED_AUDIENCES = %w[women men kids].freeze
  EDITABLE_STATUSES     = %w[incomplete].freeze
  SCHEDULABLE_STATUSES  = %w[incomplete approved].freeze
  # Sports stay editable after approval with no re-review (same rule as the schedule).
  SPORTS_EDITABLE_STATUSES = SCHEDULABLE_STATUSES
  # The academy's coaches list follows the same rule.
  COACHES_EDITABLE_STATUSES = SCHEDULABLE_STATUSES

  has_many :provider_status_changes
  has_many :branches
  has_many :gym_users
  has_many :roles
  has_many :provider_packages, dependent: :destroy
  has_many :documents, dependent: :destroy
  has_many :availability_rules, dependent: :destroy
  has_many :session_slots, dependent: :destroy
  has_many :training_reviews
  has_many :gym_reviews

  validates :audience, inclusion: { in: AUDIENCES }

  scope :for_status, ->(status) { where(status: status) if status.present? }
  scope :search, ->(query) {
    if query.present?
      where(
        "name ILIKE :q OR id IN (SELECT provider_id FROM gym_users WHERE phone ILIKE :q OR email ILIKE :q)",
        q: "%#{query}%"
      )
    end
  }

  def owner
    @owner ||= gym_users.detect(&:is_owner?)
  end

  def branch
    branches.order(:created_at).first
  end
end
