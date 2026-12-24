module Admin
  # Sports: every sport with its photo, documents and whether clients see it. URLs name a sport by its key.
  class SportsController < BaseController
    # S1 (approved 2026-12-22): 2 queries, all sports by position and all active documents.
    def index
      @sports = SportDocumentsContext.sports
      @document_counts = SportDocumentsContext.documents.group_by(&:sport_id).transform_values(&:size)
      @provider_counts = Admin::SportProvidersContext.load
    end

    def new
      @form = {}
    end

    # The photo is optional: checked before anything is saved, stored once the sport is. If storing it fails, the sport stays
    # added and the admin adds the photo again from its page.
    def create
      photo = form[:photo].presence
      mime = BannerImage.check!(photo, min_width: SportPhotoWriter::MIN_WIDTH, landscape: false) if photo
      sport = AddSportOrchestrator.call(form.except(:photo), admin: current_admin)
      return redirect_to(admin_sport_path(sport.key), alert: "#{sport.name_en} added, but the photo wasn't saved. Add it again.") if photo && !photo_saved?(sport, photo, mime)

      redirect_to admin_sport_path(sport.key), notice: "#{sport.name_en} added. It is hidden: show it when coaches are ready."
    rescue SportInputValidator::Invalid, BannerImage::Invalid => e
      @form = form.except(:photo).to_h
      @error = photo ? "#{e.message} Choose the photo again." : e.message
      render :new, status: :unprocessable_entity
    end

    # A sport's page: its names and icon (the key is only shown), photo, documents and Hide/Show. The documents are the whole
    # active list (S1's read) kept to this sport.
    def show
      @sport = SportDocumentsContext.sport_to_edit(params[:key]) or return missing
      @form = @sport.slice(:name_en, :name_ar, :icon).merge(version: @sport.row_version)
      load_documents
    end

    # S3 (approved 2026-12-22): one UPDATE that checks the row's xmin. If it changed, the page shows again as it is now.
    def update
      edit = params.fetch(:sport, {}).permit(:name_en, :name_ar, :icon, :version)
      saved = EditSportOrchestrator.call(params[:key], edit, admin: current_admin)
      return redirect_to(admin_sport_path(params[:key]), notice: "#{saved.name_en} saved.") if saved

      @error = "Someone changed this sport. Open it again."
      show_again(:conflict) { show }
    rescue EditSportOrchestrator::NotFound
      missing
    rescue SportInputValidator::Invalid => e
      @error = e.message
      show_again(:unprocessable_entity) do
        @sport = SportDocumentsContext.sport_to_edit(params[:key]) or return missing
        @form = edit.to_h
        load_documents
      end
    end

    private

    def show_again(status)
      yield
      render :show, status: status unless performed?
    end

    def load_documents = (@documents = SportDocumentsContext.documents.select { _1.sport_id == @sport.id })

    def missing = redirect_to(admin_sports_path, alert: "This sport doesn't exist.")

    def photo_saved?(sport, photo, mime)
      SportPhotoWriter.replace!(sport, photo, mime, admin_id: current_admin.id)
      true
    rescue StandardError => e
      Rails.logger.warn("sport #{sport.key} photo not saved: #{e.class}: #{e.message}")
      false
    end

    def form
      params.fetch(:sport, {}).permit(:name_en, :name_ar, :icon, :photo, documents: [ :name_en, :name_ar, :show_to_clients, { from: [] } ])
    end
  end
end
