module ProviderApp
  # GET /provider/replacements, POST /provider/replacements/:id/{accept,decline,withdraw}: the staff side of
  # "a cancelled private session and a proposed new time". An academy coach reaches it (COACH_ALLOWED) but
  # only sees and answers the requests of their own sessions; the owner sees all. Rules: ProviderApp::Replacement.
  class ReplacementsController < BaseController
    def index
      render_success(ProviderApp::Replacement.list(provider: current_provider, gym_user: current_gym_user))
    end

    # Moved to the layers (step 14 part 3, 2026-12-22); decline and withdraw keep Replacement.answer.
    def accept = render_success(AcceptReplacementOrchestrator.call(provider: current_provider, gym_user: current_gym_user, id: params[:id]))
    def decline = answer("decline")
    def withdraw = answer("withdraw")

    private

    def answer(action)
      render_success(ProviderApp::Replacement.answer(provider: current_provider, gym_user: current_gym_user, id: params[:id], action: action))
    end
  end
end
