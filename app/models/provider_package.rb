class ProviderPackage < ApplicationRecord
  belongs_to :provider
  # NULL: not known, goes with every sport. The apps get the key.
  belongs_to :sport, optional: true
  def sport_key = sport&.key
  scope :active, -> { where(archived_at: nil) }
end
