module Admin
  # The admin adds and removes photos of a provider's place, and chooses the cover.
  class ProviderPhotosController < BaseController
    before_action :load_provider

    def create
      branch = @provider.branches.find_by(id: params.dig(:photo, :branch_id))
      ProviderApp::ProviderPhotos.add!(@provider, params.dig(:photo, :image).presence, branch: branch)
      back notice: "Photo added."
    rescue ProviderApp::ProviderPhotos::Full
      back alert: "This branch already has #{ProviderApp::ProviderPhotos::MAX} photos. Remove one first."
    rescue Admin::BannerImage::Invalid => error
      back alert: error.message
    end

    def destroy
      ProviderApp::ProviderPhotos.remove!(photo)
      back notice: "Photo removed."
    end

    def cover
      ProviderApp::ProviderPhotos.make_cover!(photo)
      back notice: "Cover photo changed."
    end

    def image
      send_data Storage.current.read(photo.image_key), type: photo.image_mime, disposition: "inline"
    rescue Storage::NotFound
      head :not_found
    end

    private

    def load_provider
      @provider = Provider.find(params[:provider_id])
      Admin::ProviderEditing.check!(@provider) unless action_name == "image"
    rescue Admin::ProviderEditing::Error => error
      back alert: error.message
    end

    def photo = @provider.photos.find(params[:id])

    def back(**flash) = redirect_to(admin_provider_tab_path(@provider, "photos"), **flash)
  end
end
