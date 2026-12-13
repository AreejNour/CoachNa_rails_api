# One photo per sport for the client app's "Find training" screen. The `sport_photos` table is owned by
# the Node API (migration 0078), which serves the photos; the admin panel uploads them here.
class SportPhoto < ApplicationRecord
  self.primary_key = "sport"

  validates :sport, inclusion: { in: ProviderApp::Sports::KEYS }
  validates :image_key, :image_mime, presence: true
end
