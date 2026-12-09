class GymUser < ApplicationRecord
  belongs_to :provider
  has_many :user_branch_roles

  scope :owner, -> { where(is_owner: true) }
  # Members who haven't been removed from the provider.
  scope :current, -> { where.not(status: "removed") }
  # Members who coach ("I also coach" for an academy owner).
  scope :coaching, -> { current.where(coaches: true) }

  # Only active members may log in or refresh (invited ones haven't activated; removed ones are out).
  def can_sign_in?
    status == "active" && password_hash.present?
  end
end
