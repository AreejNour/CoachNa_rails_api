module Admin
  # Sport photos: one photo per sport (`sports.photo_key`), shown on the client app's "Find training" screen. A sport without
  # a photo shows its icon there. URLs name a sport by its key.
  # Saved by SportPhotoWriter, which the Sports page's add form uses too. Each action goes back to the sport's page.
  class SportPhotosController < BaseController
    PREFIX = SportPhotoWriter::PREFIX
    MIN_WIDTH = SportPhotoWriter::MIN_WIDTH

    before_action :load_sport, only: %i[update destroy image]

    def update
      file = params.dig(:sport_photo, :image).presence
      mime = Admin::BannerImage.check!(file, min_width: MIN_WIDTH, landscape: false)
      SportPhotoWriter.replace!(@sport, file, mime, admin_id: current_admin.id)
      redirect_to admin_sport_path(@sport.key), notice: "#{helpers.sport_name(@sport)} photo saved."
    rescue Admin::BannerImage::Invalid => error
      redirect_to admin_sport_path(@sport.key), alert: "#{helpers.sport_name(@sport)}: #{error.message}"
    end

    def destroy
      raise ActiveRecord::RecordNotFound unless @sport.photo_key

      SportPhotoWriter.remove!(@sport, admin_id: current_admin.id)
      redirect_to admin_sport_path(@sport.key), notice: "#{helpers.sport_name(@sport)} photo removed."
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
  end
end
