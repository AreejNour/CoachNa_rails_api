module Admin
  # Home banners: the photo carousel at the top of the client app's Home. List with reorder and
  # on/off, create and edit with a photo upload, delete. The Node API serves the live ones.
  #
  # A new photo is stored before the row is saved and deleted again if the save fails; the photo it
  # replaces is deleted only after the save, so a failed edit never loses the current photo.
  class HomeBannersController < BaseController
    before_action :load_banner, only: %i[edit update destroy image toggle move_up move_down]

    def index
      @audience = params[:audience].presence_in(HomeBanner::AUDIENCES)
      scope = @audience ? HomeBanner.where(audience: @audience) : HomeBanner.all
      @banners = scope.order(:audience, :position, :created_at).to_a
      @live_counts = HomeBanner::AUDIENCES.index_with { |a| HomeBanner.live(audience: a).count }
    end

    def new
      audience = params[:audience].presence_in(HomeBanner::AUDIENCES) || "client"
      @banner = HomeBanner.new(audience: audience, active: true,
                               target: audience == "coach" ? "coach_packages" : "private_coaches")
      prepare_form
    end

    def create
      @banner = HomeBanner.new(created_by_admin_id: current_admin.id)
      save_from_form(:new, photo_required: true)
    end

    def edit
      prepare_form
    end

    def update
      save_from_form(:edit, photo_required: false)
    end

    def destroy
      key = @banner.image_key
      @banner.destroy!
      Admin::BannerImage.delete(key)
      redirect_to admin_home_banners_path, notice: "Banner deleted."
    end

    # The photo for the admin's own pages (the app gets it from the Node API).
    def image
      send_data Storage.current.read(@banner.image_key), type: @banner.image_mime, disposition: "inline"
    rescue Storage::NotFound
      head :not_found
    end

    def toggle
      @banner.update_columns(active: !@banner.active, updated_at: Time.current)
      redirect_to admin_home_banners_path, notice: @banner.active ? "Banner switched on." : "Banner switched off."
    end

    def move_up
      @banner.move!(:up)
      redirect_to admin_home_banners_path
    end

    def move_down
      @banner.move!(:down)
      redirect_to admin_home_banners_path
    end

    private

    def load_banner
      @banner = HomeBanner.find(params[:id])
    end

    def save_from_form(template, photo_required:)
      @date_errors = []
      @banner.assign_attributes(banner_attributes)
      photo = form_params[:image].presence
      photo_error = nil
      mime = nil
      if photo
        begin
          mime = Admin::BannerImage.check!(photo)
        rescue Admin::BannerImage::Invalid => error
          photo_error = error.message
        end
      elsif photo_required
        photo_error = "Choose a photo for the banner."
      end

      @banner.valid?
      @banner.errors.add(:base, photo_error) if photo_error
      @date_errors.each { |field| @banner.errors.add(field, "isn't a real date") }
      return rerender(template) if @banner.errors.any?

      old_key = nil
      if photo
        stored = Admin::BannerImage.store!(photo, mime)
        old_key = @banner.image_key
        @banner.image_key = stored[:key]
        @banner.image_mime = stored[:mime]
      end

      saved = begin
        @banner.save
      rescue StandardError
        Admin::BannerImage.delete(stored[:key]) if photo
        raise
      end

      unless saved
        Admin::BannerImage.delete(stored[:key]) if photo
        return rerender(template)
      end

      Admin::BannerImage.delete(old_key) if old_key
      redirect_to admin_home_banners_path, notice: "Banner saved."
    end

    def rerender(template)
      prepare_form
      render template, status: :unprocessable_entity
    end

    def form_params
      params.fetch(:home_banner, {}).permit(
        :audience, :title_en, :title_ar, :tag_en, :tag_ar, :cta_en, :cta_ar, :target,
        :target_coach_id, :target_provider_id, :active, :starts_at, :ends_at, :image
      )
    end

    def banner_attributes
      p = form_params
      target_id = case p[:target]
                  when "coach" then p[:target_coach_id]
                  when "provider" then p[:target_provider_id]
                  end
      {
        audience: p[:audience].presence || "client", title_en: p[:title_en], title_ar: p[:title_ar], tag_en: p[:tag_en], tag_ar: p[:tag_ar],
        cta_en: p[:cta_en], cta_ar: p[:cta_ar], target: p[:target], target_id: target_id.presence,
        active: p[:active] == "1", starts_at: cairo_time(p[:starts_at], :starts_at),
        ends_at: cairo_time(p[:ends_at], :ends_at)
      }
    end

    # A datetime-local value ("2026-12-01T00:00") read as Cairo time. Blank -> nil. One that isn't
    # a real date is kept out and reported on the form.
    def cairo_time(text, field)
      return nil if text.blank?

      HomeBanner::TIME_ZONE.parse(text) || raise(ArgumentError)
    rescue ArgumentError
      @date_errors << field
      nil
    end

    def prepare_form
      @coaches = Coach.where(status: "approved").order(:full_name).pluck(:full_name, :id)
      @providers = Provider.where(status: "approved").order(:name).map { |p| [ "#{p.name} (#{p.kind})", p.id ] }
    end
  end
end
