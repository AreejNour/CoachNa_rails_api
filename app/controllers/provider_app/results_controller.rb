module ProviderApp
  class ResultsController < BaseController
    include TrainingOwnerOnly

    def show
      render_success(Results.overview(current_provider, filters))
    end

    def coach
      member = current_provider.gym_users.find_by(id: params[:id]) || raise(ApiError.new(404, "not found"))
      render_success(Results.coach(current_provider, member, filters))
    end

    private

    def filters = { from: params[:from], to: params[:to], branch_id: params[:branchId] }
  end
end
