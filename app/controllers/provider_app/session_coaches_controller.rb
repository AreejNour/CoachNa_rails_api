module ProviderApp
  # GET  /provider/sessions/:slot_id/coaches  who can take the session (and who is busy)
  # POST /provider/sessions/:slot_id/coach    the academy owner gives the session to another coach; clients are told
  # POST /provider/sessions/:slot_id/new-coach A4: the owner adds a new coach (name, gender, phone) and gives them the session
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

    def create_new
      academy_owner!
      input = NewCoachInputValidator.call!(session_id: params[:slot_id], params: params)
      result = AddCoachToSessionOrchestrator.call(provider: current_provider, by: current_gym_user, input: input)
      coach = result.coach
      render_success(SessionChangeResponseDto.new(result).as_json.merge(
                       coach: { id: coach.id, name: coach.name, phone: coach.phone, status: coach.status, appAccess: coach.app_access?, isOwner: coach.is_owner,
                                coaches: coach.coaches, sports: coach.sport_keys, branchIds: CoachBranches.active_ids_by_member([ coach ])[coach.id] || [],
                                **CoachDetails.json(coach) },
                       inviteSmsSent: coach.invite_sms_sent == true
                     ))
    end

    private

    def academy_owner!
      raise ApiError.new(403, "forbidden") unless current_provider.kind == "academy" && current_gym_user.is_owner
    end
  end
end
