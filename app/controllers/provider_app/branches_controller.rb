module ProviderApp
  class BranchesController < BaseController
    def index
      scope = current_provider.branches.order(:created_at)
      # An academy coach lists only the branches they are assigned to (the rule slots#create enforces).
      scope = scope.where(id: current_gym_user.coach_branches.select(:branch_id)) if academy_coach?
      render_success({ branches: scope.map { ProviderApp::BranchJson.call(_1) } })
    end

    def create
      require_editable!
      authorize!("branches.manage")
      attrs  = ProviderApp::BranchParams.parse(params, require_name: true, kind: current_provider.kind).merge(status: "active")
      ProviderApp::BranchParams.check_unique_name!(current_provider, attrs[:name])
      branch = Branch.transaction do
        current_provider.branches.create!(attrs).tap { ProviderApp::CoachBranches.assign_only!(current_provider) }
      end
      render_success({ branch: ProviderApp::BranchJson.call(branch) }, status: :created)
    end

    def update
      require_editable_or_area_only!
      branch = owned!(params[:id])
      authorize!("branch.edit", branch: branch)
      attrs = ProviderApp::BranchParams.parse(params, require_name: false, kind: current_provider.kind)
      ProviderApp::BranchParams.check_unique_name!(current_provider, attrs[:name], except: branch) if branch.status == "active"
      branch.update!(attrs)
      render_success({ branch: ProviderApp::BranchJson.call(branch) })
    end

    def destroy
      require_editable!
      authorize!("branches.manage")
      branch = owned!(params[:id])
      return render_success({}) if branch.status == "hidden"

      if current_provider.branches.active.count <= 1
        raise ApiError.new(409, "cannot hide the only active branch")
      end

      Branch.transaction do
        branch.update!(status: "hidden")
        ProviderApp::CoachBranches.assign_only!(current_provider)
      end
      render_success({})
    end

    private

    # What an approved provider may still change on a branch without a re-review.
    AREA_ONLY_KEYS = (%i[governorate area] + ProviderApp::BranchParams::ADDRESS_FIELDS + %i[directions what_to_bring]).freeze

    # Incomplete providers edit anything; approved ones may only set the area, the address details, what to bring and,
    # gyms excepted, the opening hours and the description (no re-review).
    def require_editable_or_area_only!
      return if Provider::EDITABLE_STATUSES.include?(current_provider.status)

      if Provider::SCHEDULABLE_STATUSES.include?(current_provider.status)
        keys = ProviderApp::BranchParams.parse(params, require_name: false, kind: current_provider.kind).keys
        allowed = current_provider.kind == "gym" ? AREA_ONLY_KEYS : AREA_ONLY_KEYS + %i[working_hours description]
        return if keys.any? && (keys - allowed).empty?
      end

      raise ApiError.new(409, "branches not editable in current state")
    end

    def require_editable!
      return if Provider::EDITABLE_STATUSES.include?(current_provider.status)

      raise ApiError.new(409, "branches not editable in current state")
    end

    def owned!(id)
      current_provider.branches.find_by(id: id) ||
        raise(ApiError.new(404, "not found"))
    end
  end
end
