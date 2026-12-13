module Admin
  # Sport photos: one photo per sport, shown on the client app's "Find training" screen. A sport without
  # a photo shows its icon there.
  #
  # A new photo is stored before the row is saved and deleted again if the save fails; the photo it
  # replaces is deleted only after the save, so a failed upload never loses the current photo.
  class SportPhotosController < BaseController
    PREFIX = "sport-photos".freeze
    MIN_WIDTH = 600

    before_action :check_sport, only: %i[update destroy image]

    def index
      @photos = SportPhoto.all.index_by(&:sport)
    end

    def update
      file = params.dig(:sport_photo, :image).presence
      mime = Admin::BannerImage.check!(file, min_width: MIN_WIDTH, landscape: false)
      stored = Admin::BannerImage.store!(file, mime, prefix: PREFIX)
      photo = SportPhoto.find_or_initialize_by(sport: params[:id])
      old_key = photo.image_key
      begin
        photo.update!(image_key: stored[:key], image_mime: stored[:mime], updated_at: Time.current)
      rescue StandardError
        Admin::BannerImage.delete(stored[:key])
        raise
      end
      Admin::BannerImage.delete(old_key)
      redirect_to admin_sport_photos_path, notice: "#{helpers.sport_name(params[:id])} photo saved."
    rescue Admin::BannerImage::Invalid => error
      redirect_to admin_sport_photos_path, alert: "#{helpers.sport_name(params[:id])}: #{error.message}"
    end

    def destroy
      photo = SportPhoto.find(params[:id])
      photo.destroy!
      Admin::BannerImage.delete(photo.image_key)
      redirect_to admin_sport_photos_path, notice: "#{helpers.sport_name(params[:id])} photo removed."
    end

    # The photo for the admin's own page (the app gets it from the Node API).
    def image
      photo = SportPhoto.find(params[:id])
      send_data Storage.current.read(photo.image_key), type: photo.image_mime, disposition: "inline"
    rescue Storage::NotFound
      head :not_found
    end

    private

    def check_sport
      raise ActiveRecord::RecordNotFound unless ProviderApp::Sports::KEYS.include?(params[:id])
    end
  end
end
