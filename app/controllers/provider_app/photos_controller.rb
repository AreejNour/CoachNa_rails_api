module ProviderApp
  # The owner's photos of the place. Editable while incomplete or approved, with no re-review.
  class PhotosController < BaseController
    before_action :require_owner!
    before_action :require_editable!, only: %i[create destroy cover]

    def index
      render_list
    end

    def create
      ProviderPhotos.add!(current_provider, params[:file])
      render_list(status: :created)
    rescue ProviderPhotos::Full
      raise ApiError.new(409, "too many photos")
    rescue Admin::BannerImage::Invalid
      raise ApiError.new(400, "invalid photo")
    end

    def destroy
      ProviderPhotos.remove!(owned!)
      render_list
    end

    def cover
      ProviderPhotos.make_cover!(owned!)
      render_list
    end

    def file
      photo = owned!
      send_data Storage.current.read(photo.image_key), type: photo.image_mime, disposition: "inline"
    rescue Storage::NotFound
      raise ApiError.new(404, "not found")
    end

    private

    def render_list(status: :ok)
      render_success({ photos: current_provider.photos.ordered.map { { id: _1.id } }, max: ProviderPhotos::MAX }, status: status)
    end

    def require_owner!
      allowed = %w[trainer academy].include?(current_provider.kind) && current_gym_user.is_owner
      raise ApiError.new(403, "forbidden") unless allowed
    end

    def require_editable!
      return if Provider::COACHES_EDITABLE_STATUSES.include?(current_provider.status)

      raise ApiError.new(409, "photos not editable")
    end

    def owned!
      current_provider.photos.find_by(id: params[:id]) || raise(ApiError.new(404, "not found"))
    end
  end
end
