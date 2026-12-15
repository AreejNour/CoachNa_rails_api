module ProviderApp
  # The owner's photos of a branch (`branchId`; an older app leaves it out and gets the first open one's). Editable while incomplete or approved, with no re-review.
  class PhotosController < BaseController
    before_action :require_owner!
    before_action :require_editable!, only: %i[create destroy cover]

    def index
      render_list(branch)
    end

    def create
      ProviderPhotos.add!(current_provider, params[:file], branch: branch)
      render_list(branch, status: :created)
    rescue ProviderPhotos::Full
      raise ApiError.new(409, "too many photos")
    rescue Admin::BannerImage::Invalid
      raise ApiError.new(400, "invalid photo")
    end

    def destroy
      photo = owned!
      ProviderPhotos.remove!(photo)
      render_list(photo.branch)
    end

    def cover
      photo = owned!
      ProviderPhotos.make_cover!(photo)
      render_list(photo.branch)
    end

    def file
      photo = owned!
      send_data Storage.current.read(photo.image_key), type: photo.image_mime, disposition: "inline"
    rescue Storage::NotFound
      raise ApiError.new(404, "not found")
    end

    private

    def render_list(branch, status: :ok)
      render_success({ photos: ProviderPhotos.of(current_provider, branch).map { { id: _1.id } }, max: ProviderPhotos::MAX }, status: status)
    end

    def branch
      return nil if params[:branchId].blank?

      current_provider.branches.find_by(id: params[:branchId]) || raise(ApiError.new(404, "not found"))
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
