module Admin
  class ProvidersController < BaseController
    STATUSES = Provider::STATUSES

    # Every gym/provider, optionally filtered by status and a name/phone/email search. Defaults to
    # those waiting for review first, newest submission first.
    def index
      @status = params[:status].presence_in(STATUSES)
      @query  = params[:q].to_s.strip

      @counts    = Provider.group(:status).count
      @providers = Provider.includes(:gym_users, :branches).for_status(@status).search(@query.presence)
        .order(Arel.sql("profile_submitted_at DESC NULLS LAST, created_at DESC"))
    end

    def show
      @provider = Provider.includes(:branches, :roles, gym_users: { user_branch_roles: [ :role, :branch ] }).find(params[:id])
    end

    def approve
      provider = Provider.find(params[:id])
      decision(provider, "Gym approved.") { Admin::ProviderDecision.approve!(provider: provider, admin: current_admin, commission: params[:commission]) }
    end

    def request_changes
      provider = Provider.find(params[:id])
      decision(provider, "Changes requested.") { Admin::ProviderDecision.request_changes!(provider: provider, admin: current_admin, reason: params[:reason]) }
    end

    def reject
      provider = Provider.find(params[:id])
      decision(provider, "Gym rejected.") { Admin::ProviderDecision.reject!(provider: provider, admin: current_admin, reason: params[:reason]) }
    end

    def suspend
      provider = Provider.find(params[:id])
      decision(provider, "Gym suspended.") { Admin::ProviderDecision.suspend!(provider: provider, admin: current_admin, reason: params[:reason]) }
    end

    def reactivate
      provider = Provider.find(params[:id])
      decision(provider, "Gym reactivated.") { Admin::ProviderDecision.reactivate!(provider: provider, admin: current_admin, reason: params[:reason]) }
    end

    def deactivate
      provider = Provider.find(params[:id])
      decision(provider, "Gym deactivated.") { Admin::ProviderDecision.deactivate!(provider: provider, admin: current_admin, reason: params[:reason]) }
    end

    private

    def decision(provider, notice)
      yield
      flash[:notice] = notice
    rescue Admin::ProviderDecision::Error => e
      flash[:alert] = e.message
    ensure
      redirect_to(safe_admin_return_to(params[:return_to]) || admin_provider_path(provider))
    end
  end
end
