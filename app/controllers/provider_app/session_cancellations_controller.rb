module ProviderApp
  # POST /provider/sessions/:slot_id/cancel          the owner cancels a session nobody holds (422 "new time
  #                                                  required" with clients in it: they move it instead)
  # POST /provider/sessions/:slot_id/cancel_leaving  from "Reassign sessions": an academy owner cancels a session
  #                                                  of a coach they are removing, with no new time
  class SessionCancellationsController < BaseController
    def create = cancel!

    def leaving = cancel!(coach_leaving: true)

    private

    def cancel!(**how)
      raise ApiError.new(403, "forbidden") unless current_gym_user.is_owner

      slot = current_provider.session_slots.find_by(id: params[:slot_id]) || raise(ApiError.new(404, "not found"))
      render_success(ProviderApp::SessionCancellation.call(provider: current_provider, slot: slot,
                                                           cancelled_by: current_gym_user, reason: params[:reason],
                                                           **how))
    end
  end
end
