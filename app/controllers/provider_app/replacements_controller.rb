module ProviderApp
  # GET /provider/replacements, POST /provider/replacements/:id/{accept,decline,withdraw}: the staff side of
  # "a cancelled private session and a proposed new time". An academy coach reaches it (COACH_ALLOWED) but
  # only sees and answers the requests of their own sessions; the owner sees all. Rules: ProviderApp::Replacement.
  class ReplacementsController < BaseController
    def index
      render_success(ProviderApp::Replacement.list(provider: current_provider, gym_user: current_gym_user))
    end

    def accept = answer("accept")
    def decline = answer("decline")
    def withdraw = answer("withdraw")

    private

    def answer(action)
      render_success(ProviderApp::Replacement.answer(provider: current_provider, gym_user: current_gym_user, id: params[:id], action: action))
    end
  end
end
