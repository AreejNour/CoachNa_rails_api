module ProviderApp
  # GET  /provider/sessions/:slot_id/busy        when its coach (or `coachId`) isn't free, to grey those times
  # GET  /provider/sessions/:slot_id/move_check  how many clients a new time suits, before sending it
  # POST /provider/sessions/:slot_id/reschedule  the owner moves a session to a new time; clients are told
  # `coachId` and `branchId` are optional: left out, the session keeps its own.
  class SessionReschedulesController < BaseController
    def busy
      render_success({ busy: ProviderApp::SessionReschedule.busy(slot: find_slot, coach_id: given(:coachId)) })
    end

    def check
      render_success(ProviderApp::SessionReschedule.check(provider: current_provider, slot: find_slot, starts_at: params[:startsAt],
                                                          coach_id: given(:coachId), branch_id: given(:branchId)))
    end

    def create
      slot = find_slot
      render_success(ProviderApp::SessionReschedule.call(provider: current_provider, slot: slot, moved_by: current_gym_user,
                                                         starts_at: params[:startsAt], note: params[:note],
                                                         coach_id: given(:coachId), branch_id: given(:branchId)))
    end

    private

    def given(key) = params[key].presence || ProviderApp::SessionReschedule::KEEP

    def find_slot
      raise ApiError.new(403, "forbidden") unless current_gym_user.is_owner

      current_provider.session_slots.find_by(id: params[:slot_id]) || raise(ApiError.new(404, "not found"))
    end
  end
end
