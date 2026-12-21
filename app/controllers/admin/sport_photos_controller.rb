module Admin
  # Sport photos: one photo per sport (`sports.photo_key`), shown on the client app's "Find training" screen. A sport without
  # a photo shows its icon there. URLs name a sport by its key.
  #
  # A new photo is stored before the row is saved and deleted again if the save fails; the photo it
  # replaces is deleted only after the save, so a failed upload never loses the current photo.
  class SportPhotosController < BaseController
    PREFIX = "sport-photos".freeze
    MIN_WIDTH = 600

    before_action :load_sport, only: %i[update destroy image]

    def index
      @sports = Sport.ordered.to_a
    end

    def update
      file = params.dig(:sport_photo, :image).presence
      mime = Admin::BannerImage.check!(file, min_width: MIN_WIDTH, landscape: false)
      stored = Admin::BannerImage.store!(file, mime, prefix: PREFIX)
      old_key = @sport.photo_key
      begin
        save_photo(stored[:key], stored[:mime])
      rescue StandardError
        Admin::BannerImage.delete(stored[:key])
        raise
      end
      Admin::BannerImage.delete(old_key) if old_key
      redirect_to admin_sport_photos_path, notice: "#{helpers.sport_name(@sport)} photo saved."
    rescue Admin::BannerImage::Invalid => error
      redirect_to admin_sport_photos_path, alert: "#{helpers.sport_name(@sport)}: #{error.message}"
    end

    def destroy
      old_key = @sport.photo_key
      raise ActiveRecord::RecordNotFound unless old_key

      save_photo(nil, nil)
      Admin::BannerImage.delete(old_key)
      redirect_to admin_sport_photos_path, notice: "#{helpers.sport_name(@sport)} photo removed."
    end

    # The photo for the admin's own page (the app gets it from the Node API).
    def image
      raise ActiveRecord::RecordNotFound unless @sport.photo_key

      send_data Storage.current.read(@sport.photo_key), type: @sport.photo_mime, disposition: "inline"
    rescue Storage::NotFound
      head :not_found
    end

    private

    def load_sport
      @sport = Sport.find_by!(key: params[:id].to_s)
    end

    def save_photo(key, mime)
      Sport.where(id: @sport.id).update_all(photo_key: key, photo_mime: mime, updated_by_admin_id: current_admin.id, updated_at: Time.current)
    end
  end
end
