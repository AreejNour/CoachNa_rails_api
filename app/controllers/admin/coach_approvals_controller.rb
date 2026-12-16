module Admin
  # The coaches of academies, one by one: who waits for the team, and the page to decide on one of them and their cards.
  class CoachApprovalsController < BaseController
    TABS = %w[ready missing all].freeze

    before_action :load_coach, except: :index

    # Oldest first. A coach whose cards aren't there yet is apart: nobody can decide on them.
    def index
      ready, missing = Admin::CoachApprovalQueue.split
      @counts = { "ready" => ready.size, "missing" => missing.size }
      @tab = params[:tab].presence_in(TABS) || "ready"
      @coaches = { "ready" => ready, "missing" => missing, "all" => ready + missing }.fetch(@tab)
    end

    def show
      @cards = ProviderApp::CoachApproval.cards(@coach)
      @booked = ProviderApp::AcademyCoaches.booked_upcoming_slots(@provider, @coach).count
    end

    def approve
      decide("#{@coach.name} is approved. The owner has been told.") { Admin::CoachApprovalDecision.approve!(coach: @coach, admin: current_admin) }
    end

    def reject
      decide("#{@coach.name} is rejected. The owner has been told why.") { Admin::CoachApprovalDecision.reject!(coach: @coach, admin: current_admin, reason: params[:reason]) }
    end

    def approve_card
      decide("Card approved.") { Admin::CoachApprovalDecision.approve_card!(coach: @coach, card: card!, admin: current_admin) }
    end

    def reject_card
      decide("Card rejected.") { Admin::CoachApprovalDecision.reject_card!(coach: @coach, card: card!, admin: current_admin, reason: params[:reason]) }
    end

    # The team has the card in hand: approved at once.
    def add_card
      ProviderApp::CoachApproval.add_card!(@coach, params[:kind].to_s, params[:file], by_admin: current_admin)
      redirect_to admin_coach_approval_path(@coach), notice: "Card added and approved."
    rescue Admin::BannerImage::Invalid => e
      redirect_to admin_coach_approval_path(@coach), alert: e.message
    rescue ApiError
      redirect_to admin_coach_approval_path(@coach), alert: "Choose which card this is."
    end

    def card
      response.headers["Cache-Control"] = "no-store"
      card = card!
      send_data Storage.current.read(card.image_key), type: card.image_mime, disposition: "inline"
    rescue Storage::NotFound, Admin::CoachApprovalDecision::Error
      head :not_found
    end

    private

    def decide(notice)
      yield
      redirect_to admin_coach_approval_path(@coach), notice: notice
    rescue Admin::CoachApprovalDecision::Error => e
      redirect_to admin_coach_approval_path(@coach), alert: e.message
    end

    def card!
      @coach.coach_cards.find_by(id: params[:card_id]) || raise(Admin::CoachApprovalDecision::Error, "The owner replaced this card. Look at the new one.")
    end

    def load_coach
      @coach = GymUser.coaching.joins(:provider).where(providers: { kind: "academy" }).find_by(id: params[:id])
      return redirect_to(admin_coach_approvals_path, alert: "Coach not found.") unless @coach

      @provider = @coach.provider
    end
  end
end
