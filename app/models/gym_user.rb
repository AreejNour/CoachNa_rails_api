class GymUser < ApplicationRecord
  belongs_to :provider

  scope :owner, -> { where(is_owner: true) }
end
