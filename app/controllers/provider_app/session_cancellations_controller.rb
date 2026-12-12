module ProviderApp
  # POST /provider/sessions/:slot_id/cancel: the owner cancels a session and its clients are told. A private
  # session may carry `proposal: {startsAt, note}`: cancel and offer the client a new time (see Replacement).
  class SessionCancellationsController < BaseController
    def create
      raise ApiError.new(403, "forbidden") unless current_gym_user.is_owner

      slot = current_provider.session_slots.find_by(id: params[:slot_id]) || raise(ApiError.new(404, "not found"))
      render_success(ProviderApp::SessionCancellation.call(provider: current_provider, slot: slot,
                                                           cancelled_by: current_gym_user, reason: params[:reason],
                                                           proposal: params[:proposal].presence))
    end
  end
end
