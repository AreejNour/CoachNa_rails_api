class ProviderPackage < ApplicationRecord
  belongs_to :provider
  scope :active, -> { where(archived_at: nil) }
end
