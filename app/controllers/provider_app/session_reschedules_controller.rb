module ProviderApp
  # GET  /provider/sessions/:slot_id/busy        when its coach (or `coachId`) isn't free, to grey those times
  # GET  /provider/sessions/:slot_id/move_check  how many clients a new time suits, before sending it
  # POST /provider/sessions/:slot_id/reschedule  the owner moves a session to a new time; clients are told
  # `coachId` and `branchId` are optional: left out, the session keeps its own.
  class SessionReschedulesController < BaseController
    def busy
      owner!
      slot = current_provider.session_slots.find_by(id: params[:slot_id]) || raise(ApiError.new(404, "not found"))
      render_success({ busy: ProviderApp::SessionReschedule.busy(slot: slot, coach_id: params[:coachId].presence || ProviderApp::SessionReschedule::KEEP) })
    end

    def check
      owner!
      render_success(CheckMoveOrchestrator.call(provider: current_provider, input: input))
    end

    def create
      owner!
      result = MoveSessionOrchestrator.call(provider: current_provider, by: current_gym_user, input: input(note: params[:note]))
      render_success(MoveSessionResponseDto.new(result).as_json)
    end

    private

    def input(**note)
      MoveSessionInputValidator.call!(session_id: params[:slot_id], starts_at: params[:startsAt], coach_id: params[:coachId], branch_id: params[:branchId], **note)
    end

    def owner!
      raise ApiError.new(403, "forbidden") unless current_gym_user.is_owner
    end
  end
end
