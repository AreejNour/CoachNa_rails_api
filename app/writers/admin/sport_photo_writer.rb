# Locks: none. Of two admins setting a photo, the last one wins (as on the Sport photos page since it was added).
module Admin
  # Saves a sport's photo (`sports.photo_key`). A new photo is stored before the row is saved and deleted again if the save
  # fails; the photo it replaces is deleted only after the save, so a failed upload never loses the current photo.
  class SportPhotoWriter
    PREFIX = "sport-photos".freeze
    MIN_WIDTH = 600

    class << self
      # `mime`: from BannerImage.check!(file, min_width: MIN_WIDTH, landscape: false).
      def replace!(sport, file, mime, admin_id:)
        stored = BannerImage.store!(file, mime, prefix: PREFIX)
        begin
          save!(sport, stored[:key], stored[:mime], admin_id: admin_id)
        rescue StandardError
          BannerImage.delete(stored[:key])
          raise
        end
        BannerImage.delete(sport.photo_key) if sport.photo_key
      end

      def remove!(sport, admin_id:)
        save!(sport, nil, nil, admin_id: admin_id)
        BannerImage.delete(sport.photo_key)
      end

      private

      def save!(sport, key, mime, admin_id:)
        Sport.where(id: sport.id).update_all(photo_key: key, photo_mime: mime, updated_by_admin_id: admin_id, updated_at: Time.current)
      end
    end
  end
end
