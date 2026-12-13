module ProviderApp
  # Photos of the place: add, remove, choose the cover. Shared by the provider API and the admin panel.
  # Callers check who may do it; this applies the rules. Not reviewed before they show: the admin can
  # remove any of them on the provider's page.
  module ProviderPhotos
    class Full < StandardError; end

    MAX = 10
    MIN_WIDTH = 600
    PREFIX = "provider-photos".freeze

    class << self
      # Raises Admin::BannerImage::Invalid (with a message) for a file that can't be used, Full past MAX.
      def add!(provider, file)
        mime = Admin::BannerImage.check!(file, min_width: MIN_WIDTH, landscape: false)
        stored = nil
        provider.with_lock do
          raise Full if provider.photos.count >= MAX

          stored = Admin::BannerImage.store!(file, mime, prefix: PREFIX)
          provider.photos.create!(image_key: stored[:key], image_mime: stored[:mime],
                                  position: (provider.photos.maximum(:position) || 0) + 1)
        end
      rescue StandardError
        Admin::BannerImage.delete(stored[:key]) if stored
        raise
      end

      def remove!(photo)
        photo.destroy!
        Admin::BannerImage.delete(photo.image_key)
      end

      # The cover is the first one.
      def make_cover!(photo)
        photo.provider.with_lock do
          photo.update!(position: photo.provider.photos.minimum(:position) - 1)
        end
      end
    end
  end
end
