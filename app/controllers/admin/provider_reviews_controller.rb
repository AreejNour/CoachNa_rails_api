module Admin
  # Reviews of academies and private coaches: the list, and Hide / Show on one review (milestone 7b, owner decisions 2026-12-24).
  class ProviderReviewsController < BaseController
    def index
      @status = params[:status].presence_in(ProviderReviewsContext::STATUSES.keys)
      @page = ProviderReviewsContext.load(page: [ params[:page].to_i, 1 ].max, status: @status)
    end

    def hide = change("hidden", "Hidden. Clients no longer see this review, and it no longer counts in the score.", "This review was already hidden.")

    def show_again = change("visible", "Shown again. Clients see this review and it counts in the score.", "This review was already shown.")

    private

    def change(to, done, already)
      review = TrainingReview.find_by(id: params[:id])
      return head(:not_found) unless review

      back = safe_return_to
      if ReviewVisibilityWriter.save!(review_id: review.id, to: to)
        redirect_to back, notice: done
      else
        redirect_to back, alert: already
      end
    end

    # Only an admin page of this app; anything else goes back to the list.
    def safe_return_to
      path = params[:return_to].to_s
      path.start_with?("/admin/") && !path.start_with?("//") ? path : admin_provider_reviews_path
    end
  end
end
