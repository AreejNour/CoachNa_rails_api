module ProviderApp
  # The cards of an academy's coach, and sending a rejected coach to CoachNa again. Owner only; open in every status the
  # owner works in, also while the academy is reviewed, so a coach can be put right at any time.
  class CoachCardsController < BaseController
    before_action :require_academy_owner!
    before_action :load_coach

    def create
      CoachApproval.add_card!(@coach, params[:kind].to_s, params[:file])
      render_approval(status: :created)
    rescue Admin::BannerImage::Invalid
      raise ApiError.new(400, "invalid photo")
    end

    def send_again
      CoachApproval.send_again!(@coach)
      render_approval
    end

    def file
      card = @coach.coach_cards.find_by(id: params[:card_id]) || raise(ApiError.new(404, "not found"))
      response.headers["Cache-Control"] = "no-store"
      send_data Storage.current.read(card.image_key), type: card.image_mime, disposition: "inline"
    rescue Storage::NotFound
      raise ApiError.new(404, "not found")
    end

    private

    def render_approval(status: :ok)
      render_success({ approval: CoachApproval.json(@coach.reload) }, status: status)
    end

    def require_academy_owner!
      raise ApiError.new(403, "forbidden") unless current_provider.kind == "academy" && current_gym_user.is_owner
      raise ApiError.new(409, "coaches not editable") unless CoachApproval::OPEN_STATUSES.include?(current_provider.status)
    end

    def load_coach
      @coach = current_provider.gym_users.current.find_by(id: params[:id]) || raise(ApiError.new(404, "not found"))
    end
  end
end
