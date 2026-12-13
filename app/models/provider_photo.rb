# A photo of a private coach's or academy's place, shown to clients on its page (Node serves it). The first
# by position is the cover. Added and removed only through ProviderApp::ProviderPhotos, which also
# keeps the files.
class ProviderPhoto < ApplicationRecord
  belongs_to :provider

  scope :ordered, -> { order(:position, :created_at) }
end
