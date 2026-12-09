module ProviderApp
  class BranchesController < BaseController
    def index
      branches = current_provider.branches.order(:created_at).map { ProviderApp::BranchJson.call(_1) }
      render_success({ branches: branches })
    end

    def create
      require_editable!
      authorize!("branches.manage")
      attrs  = ProviderApp::BranchParams.parse(params, require_name: true).merge(status: "active")
      branch = current_provider.branches.create!(attrs)
      render_success({ branch: ProviderApp::BranchJson.call(branch) }, status: :created)
    end

    def update
      require_editable_or_area_only!
      branch = owned!(params[:id])
      authorize!("branch.edit", branch: branch)
      branch.update!(ProviderApp::BranchParams.parse(params, require_name: false))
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

      branch.update!(status: "hidden")
      render_success({})
    end

    private

    AREA_KEYS = %w[governorate area].freeze
    RAILS_PARAMS = %w[id controller action format branch].freeze

    # Incomplete providers edit anything; approved ones may only set the area (no re-review).
    def require_editable_or_area_only!
      return if Provider::EDITABLE_STATUSES.include?(current_provider.status)

      body_keys = request.request_parameters.keys.map(&:to_s) - RAILS_PARAMS
      if Provider::SCHEDULABLE_STATUSES.include?(current_provider.status) &&
         body_keys.any? && (body_keys - AREA_KEYS).empty?
        return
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
