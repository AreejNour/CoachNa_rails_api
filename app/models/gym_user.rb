class GymUser < ApplicationRecord
  belongs_to :provider
  has_many :user_branch_roles

  scope :owner, -> { where(is_owner: true) }
end
