module ProviderApp
  # GET  /provider/sessions/:slot_id/coaches  who can take the session (and who is busy)
  # POST /provider/sessions/:slot_id/coach    the academy owner gives the session to another coach; clients are told
  class SessionCoachesController < BaseController
    def index
      academy_owner!
      slot = current_provider.session_slots.find_by(id: params[:slot_id]) || raise(ApiError.new(404, "not found"))
      render_success({ coaches: ProviderApp::SessionCoachChange.candidates(provider: current_provider, slot: slot) })
    end

    def create
      academy_owner!
      input = GiveSessionInputValidator.call!(session_id: params[:slot_id], coach_id: params[:coachId], note: params[:note])
      result = GiveSessionOrchestrator.call(provider: current_provider, by: current_gym_user, input: input)
      render_success(SessionChangeResponseDto.new(result).as_json)
    end

    private

    def academy_owner!
      raise ApiError.new(403, "forbidden") unless current_provider.kind == "academy" && current_gym_user.is_owner
    end
  end
end
