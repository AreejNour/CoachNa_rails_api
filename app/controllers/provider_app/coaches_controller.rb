module ProviderApp
  # An academy owner's coaches list: add (invited, no password until they activate), edit, remove.
  # Owner only, academies only. Editable while incomplete or approved, with no re-review.
  class CoachesController < BaseController
    NAME_MAX = 100

    before_action :require_academy_owner!
    before_action :require_editable!, except: :index

    def index
      coaches = current_provider.gym_users.current.order(is_owner: :desc, created_at: :asc)
      assigned = CoachBranches.active_ids_by_member(coaches)
      render_success({ coaches: coaches.map { json(_1, assigned[_1.id] || []) } })
    end

    def create
      name   = CoachApp::Input.trimmed(params[:name].to_s, max: NAME_MAX)
      phone  = CoachApp::Input.phone(params[:phone], params[:country])
      sports = coach_sports(params.fetch(:sports, []))
      branch_ids = CoachBranches.parse(params[:branchIds], provider: current_provider) if params.key?(:branchIds)

      coach = current_provider.gym_users.find_by(phone: phone, status: "removed")
      raise ApiError.new(409, "phone already registered") if coach.nil? && phone_taken?(phone)

      coach ||= current_provider.gym_users.new(phone: phone)
      GymUser.transaction do
        coach.update!(name: name, sports: sports, status: "invited", password_hash: nil, coaches: true, is_owner: false)
        CoachBranches.assign!(coach, branch_ids.presence || default_branch_ids, provider: current_provider, keep_busy: true)
      end
      render_success({ coach: json(coach) }, status: :created)
    rescue ActiveRecord::RecordNotUnique
      raise ApiError.new(409, "phone already registered")
    end

    def update
      coach = owned!(params[:id])
      attrs = {}
      attrs[:name]    = CoachApp::Input.trimmed(params[:name].to_s, max: NAME_MAX) if params.key?(:name)
      attrs[:sports]  = coach_sports(params[:sports]) if params.key?(:sports)
      attrs[:coaches] = coaches_flag(coach) if params.key?(:coaches)
      branch_ids = CoachBranches.parse(params[:branchIds], provider: current_provider) if params.key?(:branchIds)
      CoachApp::Input.invalid! if attrs.empty? && branch_ids.nil?

      GymUser.transaction do
        coach.update!(attrs) if attrs.any?
        CoachBranches.assign!(coach, branch_ids, provider: current_provider) if branch_ids
      end
      render_success({ coach: json(coach) })
    end

    def destroy
      coach = owned!(params[:id])
      raise ApiError.new(409, "cannot remove the owner") if coach.is_owner

      GymUser.transaction do
        coach.update!(status: "removed", sports: [])
        RefreshTokens.revoke_all(coach.id)
        stop_future_sessions(coach)
      end
      render_success({})
    end

    private

    # A removed coach runs no more sessions: their weekly rules stop publishing and their future
    # unbooked open slots go. Booked ones stay for the owner to sort out with the client.
    def stop_future_sessions(coach)
      rules = current_provider.availability_rules.where(coach_id: coach.id)
      rules.find_each { |rule| SlotGenerator.purge_future_open(rule) }
      rules.update_all(published: false, updated_at: Time.current)
      current_provider.session_slots.upcoming.open.where(coach_id: coach.id, booked_count: 0).delete_all
    end

    # A one-branch academy needs no choice; with several, the owner must pick (assign! raises 400).
    def default_branch_ids
      ids = current_provider.branches.active.pluck(:id)
      ids.size == 1 ? ids : []
    end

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

    # Coaches get their own sports only while the academy has no single academy sport.
    def coach_sports(value)
      sports = Sports.parse_coach(value)
      raise ApiError.new(409, "academy sport set") if sports.any? && current_provider.sports.any?

      sports
    end

    # Only the owner's "I also coach" can be switched; a coach is always a coach.
    def coaches_flag(coach)
      value = params[:coaches]
      CoachApp::Input.invalid! unless coach.is_owner && [ true, false ].include?(value)
      value
    end

    def phone_taken?(phone)
      # A removed member's phone is free again (the unique index ignores removed rows).
      GymUser.current.exists?(phone: phone) || Coach.exists?(phone: phone)
    end

    def json(coach, branch_ids = CoachBranches.active_ids_by_member([ coach ])[coach.id] || [])
      {
        id: coach.id,
        name: coach.name,
        phone: coach.phone,
        status: coach.status,
        isOwner: coach.is_owner,
        coaches: coach.coaches,
        sports: coach.sports,
        branchIds: branch_ids
      }
    end
  end
end
