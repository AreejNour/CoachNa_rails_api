# The sports CoachNa offers (table from Node migration 0116). Inside the servers a sport is its id; the apps still
# send and receive its key. `shown`: whether clients see it (coaches can still choose a hidden one).
class Sport < ApplicationRecord
  belongs_to :updated_by_admin, class_name: "AdminUser", optional: true
  has_many :provider_sports
  has_many :coach_sports

  # Two sports may share a position (sports added at once): then by name.
  scope :ordered, -> { order(:position, :name_en) }
end
