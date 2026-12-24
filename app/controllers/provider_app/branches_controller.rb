module ProviderApp
  class BranchesController < BaseController
    def index
      scope = current_provider.branches.order(:created_at)
      # An academy coach lists only the branches they are assigned to (the rule slots#create enforces).
      scope = scope.where(id: current_gym_user.coach_branches.select(:branch_id)) if academy_coach?
      # Photos are the owner's to see and change; a gym has none.
      photos = current_gym_user.is_owner && current_provider.kind != "gym" ? ProviderApp::ProviderPhotos.ids_by_branch(current_provider) : nil
      render_success({ branches: scope.map { |b| ProviderApp::BranchJson.call(b).merge(photos ? { photoIds: photos.fetch(b.id, []) } : {}) } })
    end

    def create
      require_editable!
      authorize!("branches.manage")
      attrs  = ProviderApp::BranchParams.parse(params, require_name: true, kind: current_provider.kind).merge(status: "active")
      ProviderApp::BranchParams.check_unique_name!(current_provider, attrs[:name])
      branch = Branch.transaction do
        ProviderApp::FillBranchTimetableOrchestrator.lock_place!(current_provider) # A4: see that orchestrator
        current_provider.branches.create!(attrs).tap do |added|
          ProviderApp::CoachBranches.assign_only!(current_provider)
          ProviderApp::FillBranchTimetableOrchestrator.call(provider: current_provider, branch: added)
        end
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

      if current_provider.kind == "gym"
        raise ApiError.new(409, "cannot hide the only active branch") if current_provider.branches.active.count <= 1

        branch.update!(status: "hidden")
      else
        ProviderApp::BranchHiding.hide!(current_provider, branch)
      end
      render_success({})
    end

    # A hidden one, open to clients again. Gyms have no such button.
    def open
      raise ApiError.new(403, "forbidden") if current_provider.kind == "gym"

      require_editable!
      authorize!("branches.manage")
      branch = owned!(params[:id])
      ProviderApp::BranchHiding.open!(current_provider, branch) if branch.status == "hidden"
      render_success({ branch: ProviderApp::BranchJson.call(branch) })
    end

    private

    # What an approved gym may still change on a branch without a re-review.
    AREA_ONLY_KEYS = (%i[governorate area] + ProviderApp::BranchParams::ADDRESS_FIELDS + %i[directions what_to_bring]).freeze

    # Incomplete providers edit anything. An approved private coach or academy too, with no new review, except the
    # session length, which is changed with the weekly times. An approved gym only the keys above.
    def require_editable_or_area_only!
      return if Provider::EDITABLE_STATUSES.include?(current_provider.status)

      if Provider::SCHEDULABLE_STATUSES.include?(current_provider.status)
        keys = ProviderApp::BranchParams.parse(params, require_name: false, kind: current_provider.kind).keys
        return if keys.any? && (current_provider.kind == "gym" ? (keys - AREA_ONLY_KEYS).empty? : same_length?)
      end

      raise ApiError.new(409, "branches not editable in current state")
    end

    def same_length?
      !params.key?(:sessionMinutes) || current_provider.branches.exists?(id: params[:id].to_s, session_minutes: params[:sessionMinutes])
    end

    def require_editable!
      return if Provider::EDITABLE_STATUSES.include?(current_provider.status)
      return if current_provider.status == "approved" && current_provider.kind != "gym"

      raise ApiError.new(409, "branches not editable in current state")
    end

    def owned!(id)
      current_provider.branches.find_by(id: id) ||
        raise(ApiError.new(404, "not found"))
    end
  end
end
