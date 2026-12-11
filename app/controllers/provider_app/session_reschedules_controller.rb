module ProviderApp
  # GET  /provider/sessions/:slot_id/busy       the coach's other open sessions (to warn before picking a time)
  # POST /provider/sessions/:slot_id/reschedule  the owner moves a session to a new time; clients are told
  class SessionReschedulesController < BaseController
    def busy
      render_success({ busy: ProviderApp::SessionReschedule.busy(slot: find_slot) })
    end

    def create
      slot = find_slot
      render_success(ProviderApp::SessionReschedule.call(provider: current_provider, slot: slot, moved_by: current_gym_user,
                                                         starts_at: params[:startsAt], note: params[:note]))
    end

    private

    def find_slot
      raise ApiError.new(403, "forbidden") unless current_gym_user.is_owner

      current_provider.session_slots.find_by(id: params[:slot_id]) || raise(ApiError.new(404, "not found"))
    end
  end
end
