# What the apps show, one row per feature. The Node API owns the table (0107) and reads it too. A missing row counts as off.
class AppFeature < ApplicationRecord
  self.primary_key = "key"

  # In the order of the admin page.
  KEYS = %w[academies private_coaches gyms nutrition meal_calcs healthy_food].freeze
  KIND_KEYS = { "academy" => "academies", "trainer" => "private_coaches", "gym" => "gyms" }.freeze

  belongs_to :updated_by_admin, class_name: "AdminUser", optional: true

  def self.enabled?(key) = exists?(key: key, enabled: true)

  # The feature that shows this kind of provider.
  def self.for_kind(kind) = KIND_KEYS.fetch(kind)

  # { "academies" => true, ... }: every feature, on or off.
  def self.to_h_for_apps
    on = where(enabled: true).pluck(:key)
    KEYS.index_with { on.include?(_1) }
  end

  # Sign-up for a feature that is off; one of them being on is enough.
  def self.require_any!(*keys)
    raise ApiError.new(403, "feature off") unless exists?(key: keys, enabled: true)
  end
end
