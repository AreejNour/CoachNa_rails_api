# A photo of a private coach's or academy's branch, shown to clients on its page (Node serves it). The first
# by position is the branch's cover. One with no branch is from before branches had their own: it counts as the
# first open branch's (ProviderApp::ProviderPhotos.of). Added and removed only through ProviderApp::ProviderPhotos, which also
# keeps the files.
class ProviderPhoto < ApplicationRecord
  belongs_to :provider
  belongs_to :branch, optional: true

  scope :ordered, -> { order(:position, :created_at) }
end
