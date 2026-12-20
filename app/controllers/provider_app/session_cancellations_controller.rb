module ProviderApp
  # POST /provider/sessions/:slot_id/cancel          the owner cancels a session nobody holds (422 "new time
  #                                                  required" with clients in it: they move it instead)
  # POST /provider/sessions/:slot_id/cancel_leaving  from "Reassign sessions": an academy owner cancels a session
  #                                                  of a coach they are removing, with no new time
  class SessionCancellationsController < BaseController
    def create = cancel!(leaving: false)

    def leaving = cancel!(leaving: true)

    private

    def cancel!(leaving:)
      raise ApiError.new(403, "forbidden") unless current_gym_user.is_owner

      input = CancelSessionInputValidator.call!(session_id: params[:slot_id], reason: params[:reason], leaving: leaving)
      result = CancelSessionOrchestrator.call(provider: current_provider, by: current_gym_user, input: input)
      render_success(CancelSessionResponseDto.new(result).as_json)
    end
  end
end
