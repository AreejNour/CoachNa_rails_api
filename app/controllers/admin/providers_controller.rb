module Admin
  class ProvidersController < BaseController
    STATUSES = Provider::STATUSES
    AUDIENCE_LABELS = Admin::ProviderScheduleController::AUDIENCE_LABELS

    # Every gym/provider, optionally filtered by status and a name/phone/email search. Defaults to
    # those waiting for review first, newest submission first.
    def index
      @status = params[:status].presence_in(STATUSES)
      @query  = params[:q].to_s.strip

      @counts    = Provider.group(:status).count
      @providers = Provider.includes(:gym_users, :branches).for_status(@status).search(@query.presence)
        .order(Arel.sql("profile_submitted_at DESC NULLS LAST, created_at DESC"))
    end

    def new
      @kind = params[:kind].presence_in(Admin::ProviderCreation::KINDS) || "trainer"
      @form = { branches: { "0" => {} } }
    end

    def create
      attrs = params[:provider].is_a?(ActionController::Parameters) ? params[:provider] : ActionController::Parameters.new
      provider = Admin::ProviderCreation.call(admin: current_admin, params: attrs)
      redirect_to admin_provider_path(provider), notice: "#{helpers.provider_kind_label(provider)} created and approved."
    rescue Admin::ProviderCreation::Invalid => e
      @errors = e.errors + [ "Choose the files again." ]
      @kind = attrs[:kind].to_s.presence_in(Admin::ProviderCreation::KINDS) || "trainer"
      @form = attrs.permit(:name, :phone, :country, :email, :owner_coaches,
                           :commission, :audience, :people_of_determination, :certification_name, :certification_issuer, sports: [], owner_sports: [],
                           branches: [ :name, :governorate, :area ]).to_h
      render :new, status: :unprocessable_entity
    end

    def show
      @provider = Provider.includes(:branches, :roles, gym_users: { user_branch_roles: [ :role, :branch ] }).find(params[:id])
      @documents = @provider.documents.order(:kind, :created_at)
      @review_gaps = @provider.status == "pending_review" ? ProviderApp::ReviewStatus.missing(@provider) : []
    end

    # Fixes the owner's name/phone while they are still invited.
    def update_owner
      provider = Provider.find(params[:id])
      owner = params[:owner].is_a?(ActionController::Parameters) ? params[:owner] : ActionController::Parameters.new
      Admin::ProviderOwnerUpdate.call(provider: provider, name: owner[:name], phone: owner[:phone], country: owner[:country])
      redirect_to admin_provider_path(provider), notice: "Owner updated."
    rescue Admin::ProviderOwnerUpdate::Invalid => e
      redirect_to admin_provider_path(provider), alert: e.message
    end

    # Sets who the provider is for (everyone, women, men or kids) while it can still be edited.
    def update_audience
      provider = Provider.find(params[:id])
      Admin::ProviderEditing.check!(provider)
      audience = params[:audience].to_s
      CoachApp::Input.invalid! unless Provider::AUDIENCES.include?(audience)
      # Only a real change runs the session rewrite, so saving just the tag never touches sessions.
      changed = audience != provider.audience
      Provider.transaction do
        ProviderApp::ProviderAudience.set!(provider, audience) if changed
        provider.update!(people_of_determination: params[:people_of_determination].to_s == "1")
      end
      label = AUDIENCE_LABELS.fetch(audience)
      notice = "Who this is for: #{label}."
      notice += " Upcoming sessions without bookings were updated." if changed && ProviderApp::ProviderAudience.locked?(provider)
      notice += " Trains people of determination." if provider.people_of_determination
      redirect_to admin_provider_path(provider), notice: notice
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_path(provider), alert: e.message
    rescue ApiError
      redirect_to admin_provider_path(provider), alert: "Choose who this is for"
    end

    def approve
      provider = Provider.find(params[:id])
      decision(provider, "#{helpers.provider_kind_label(provider)} approved.") { Admin::ProviderDecision.approve!(provider: provider, admin: current_admin, commission: params[:commission]) }
    end

    def request_changes
      provider = Provider.find(params[:id])
      decision(provider, "Changes requested.") { Admin::ProviderDecision.request_changes!(provider: provider, admin: current_admin, reason: params[:reason]) }
    end

    def reject
      provider = Provider.find(params[:id])
      decision(provider, "#{helpers.provider_kind_label(provider)} rejected.") { Admin::ProviderDecision.reject!(provider: provider, admin: current_admin, reason: params[:reason]) }
    end

    def suspend
      provider = Provider.find(params[:id])
      decision(provider, "#{helpers.provider_kind_label(provider)} suspended.") { Admin::ProviderDecision.suspend!(provider: provider, admin: current_admin, reason: params[:reason]) }
    end

    def reactivate
      provider = Provider.find(params[:id])
      decision(provider, "#{helpers.provider_kind_label(provider)} reactivated.") { Admin::ProviderDecision.reactivate!(provider: provider, admin: current_admin, reason: params[:reason]) }
    end

    def deactivate
      provider = Provider.find(params[:id])
      decision(provider, "#{helpers.provider_kind_label(provider)} deactivated.") { Admin::ProviderDecision.deactivate!(provider: provider, admin: current_admin, reason: params[:reason]) }
    end

    # Opens one of the provider's verification documents. Another provider's, or a file that is
    # missing or outside the documents folder, is 404.
    def document
      provider = Provider.find(params[:id])
      doc = provider.documents.find(params[:document_id])
      path = doc.file_path
      return head(:not_found) unless ProviderApp::DocumentStorage.under_root?(path) && File.exist?(path)

      response.headers["Cache-Control"] = "no-store"
      send_data File.binread(path), type: doc.content_type.presence || "application/octet-stream", disposition: "inline"
    rescue ActiveRecord::RecordNotFound
      head :not_found
    end

    def approve_document
      provider = Provider.find(params[:id])
      document = Admin::ProviderDocumentReview.approve!(document: provider.documents.find(params[:document_id]))
      redirect_to admin_provider_path(provider), notice: "#{helpers.provider_document_label(document)} approved."
    end

    # Rejects one document with a reason the coach sees in the app.
    def reject_document
      provider = Provider.find(params[:id])
      document = provider.documents.find(params[:document_id])
      Admin::ProviderDocumentReview.reject!(document: document, reason: params[:reason])
      redirect_to admin_provider_path(provider), notice: "#{helpers.provider_document_label(document)} rejected."
    rescue Admin::ProviderDocumentReview::Error => e
      redirect_to admin_provider_path(provider), alert: e.message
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
