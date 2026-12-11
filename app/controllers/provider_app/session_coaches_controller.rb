module ProviderApp
  # GET  /provider/sessions/:slot_id/coaches  who can take the session (and who is busy)
  # POST /provider/sessions/:slot_id/coach    the academy owner gives the session to another coach; clients are told
  class SessionCoachesController < BaseController
    def index
      render_success({ coaches: ProviderApp::SessionCoachChange.candidates(provider: current_provider, slot: find_slot) })
    end

    def create
      slot = find_slot
      render_success(ProviderApp::SessionCoachChange.call(provider: current_provider, slot: slot, changed_by: current_gym_user,
                                                          coach_id: params[:coachId], note: params[:note]))
    end

    private

    def find_slot
      raise ApiError.new(403, "forbidden") unless current_provider.kind == "academy" && current_gym_user.is_owner

      current_provider.session_slots.find_by(id: params[:slot_id]) || raise(ApiError.new(404, "not found"))
    end
  end
end
