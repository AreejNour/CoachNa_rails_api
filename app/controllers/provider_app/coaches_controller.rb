module ProviderApp
  # An academy owner's coaches list: add (invited, no password until they activate), edit, remove.
  # Owner only, academies only. Editable while incomplete or approved, with no re-review.
  class CoachesController < BaseController
    before_action :require_academy_owner!
    before_action :require_editable!, only: %i[create destroy]

    def index
      coaches = current_provider.gym_users.current.includes(:provider, coach_sports: :sport).order(is_owner: :desc, created_at: :asc).to_a
      documents = CoachDocumentsDto.load(coaches)
      assigned = CoachBranches.active_ids_by_member(coaches)
      render_success({ coaches: coaches.map { json(_1, assigned[_1.id] || [], documents.for(_1)) } })
    end

    def create
      phone = CoachApp::Input.phone(params[:phone], params[:country])
      coach = AcademyCoaches.add!(
        current_provider, name: params[:name].to_s, phone: phone, sports: params.fetch(:sports, []),
                          branch_ids: (params[:branchIds] if params.key?(:branchIds)), details: CoachDetails.given(params),
                          app_access: params.key?(:appAccess) ? params[:appAccess] : true
      )
      # No app access: no invite to speak of (null).
      render_success({ coach: json(coach), inviteSmsSent: (coach.invite_sms_sent == true if coach.app_access?) }, status: :created)
    end

    def update
      coach = owned!(params[:id])
      # While CoachNa reviews the academy, only a coach they sent back can be changed.
      require_editable! unless current_provider.status == "pending_review" && coach.approval_status == "rejected"
      given = ->(key) { params.key?(key) ? params[key] : AcademyCoaches::KEEP }
      coach = AcademyCoaches.update!(
        current_provider, coach, name: given.(:name), sports: given.(:sports),
                                 coaches: given.(:coaches), branch_ids: given.(:branchIds),
                                 details: CoachDetails.given(params), app_access: given.(:appAccess)
      )
      render_success({ coach: json(coach) })
    end

    def destroy
      AcademyCoaches.remove!(current_provider, owned!(params[:id]))
      render_success({})
    end

    private

    def require_academy_owner!
      raise ApiError.new(403, "forbidden") unless current_provider.kind == "academy" && current_gym_user.is_owner
    end

    def require_editable!
      return if Provider::COACHES_EDITABLE_STATUSES.include?(current_provider.status)

      raise ApiError.new(409, "coaches not editable")
    end

    def owned!(id)
      current_provider.gym_users.current.find_by(id: id) || raise(ApiError.new(404, "not found"))
    end

    def json(coach, branch_ids = CoachBranches.active_ids_by_member([ coach ])[coach.id] || [], documents = CoachDocumentsDto.load([ coach ]).for(coach))
      {
        id: coach.id,
        name: coach.name,
        phone: coach.phone,
        status: coach.status,
        appAccess: coach.app_access?,
        isOwner: coach.is_owner,
        coaches: coach.coaches,
        sports: coach.sport_keys,
        branchIds: branch_ids,
        approval: (CoachApprovalResponseDto.new(coach, documents).as_json if coach.coaches),
        **CoachDetails.json(coach)
      }
    end
  end
end
