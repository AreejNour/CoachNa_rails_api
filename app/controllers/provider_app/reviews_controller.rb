module ProviderApp
  # A provider reads the reviews clients left them (read-only). Writes happen in the Node client app.
  class ReviewsController < BaseController
    def index
      render_success(ReviewList.call(current_provider))
    end
  end
end
