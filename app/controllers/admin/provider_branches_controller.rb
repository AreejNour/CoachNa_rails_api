module Admin
  # An admin adds, edits, hides and restores the branches of a private coach or academy. Every
  # data rule lives in ProviderApp::BranchParams; this controller converts the form into its
  # camelCase hash and turns its ApiErrors into form errors.
  class ProviderBranchesController < BaseController
    include Admin::FormNumbers

    INVALID = "Check the values: name 1-100 characters, description up to " \
              "#{ProviderApp::ProfileFieldParams::DESCRIPTION_MAX} characters, choose a governorate and area, " \
              "session length 30, 45, 60 or 90 minutes.".freeze

    FIELD_ERRORS = {
      name: "The branch name must be 1-100 characters.",
      description: "The description can be up to #{ProviderApp::ProfileFieldParams::DESCRIPTION_MAX} characters.",
      duplicate_name: "Another active branch already has this name.",
      area: "Choose a governorate and an area from the list.",
      session_minutes: "Session length must be 30, 45, 60 or 90 minutes.",
      street: "The street can be up to #{ProviderApp::BranchParams::ADDRESS_MAX} characters.",
      building: "The building can be up to #{ProviderApp::BranchParams::ADDRESS_MAX} characters.",
      floor: "The floor can be up to #{ProviderApp::BranchParams::ADDRESS_MAX} characters.",
      landmark: "The landmark can be up to #{ProviderApp::BranchParams::ADDRESS_MAX} characters.",
      directions: "The directions can be up to #{ProviderApp::BranchParams::DIRECTIONS_MAX} characters.",
      what_to_bring: "What to bring can be up to #{ProviderApp::BranchParams::BRING_MAX} characters.",
      pool_note: "The line about the pool can be up to #{ProviderApp::BranchParams::POOL_NOTE_MAX} characters."
    }.freeze

    # Optional texts: a blank one is saved as empty.
    TEXT_FIELDS = (ProviderApp::BranchParams::ADDRESS_FIELDS + %i[directions what_to_bring pool_note]).freeze

    before_action :load_provider, except: :show
    before_action :load_branch, only: %i[edit update hide restore update_single_prices]

    def new
      @branch = @provider.branches.new
      @form = { session_minutes: 60 }
    end

    def create
      attrs = parse_form(require_name: true, clear_description: false)
      ProviderApp::BranchParams.check_unique_name!(@provider, attrs[:name])
      Branch.transaction do
        ProviderApp::FillBranchTimetableOrchestrator.lock_place!(@provider) # A4: see that orchestrator
        added = @provider.branches.create!(attrs.merge(status: "active"))
        ProviderApp::CoachBranches.assign_only!(@provider)
        ProviderApp::FillBranchTimetableOrchestrator.call(provider: @provider, branch: added)
      end
      redirect_to admin_provider_tab_path(@provider, "branches"), notice: "Branch added."
    rescue ApiError => e
      @branch = @provider.branches.new
      render_invalid(:new, e)
    end

    # One branch: its photos, weekly times and next sessions (owner decision 2026-12-24, milestone 4). Readable for any
    # place, also one that can no longer be edited.
    # Query shape (approved 2026-12-24): the branch by id under its place; weekly times by availability_rules_provider_branch_idx;
    # the next 5 open sessions by session_slots_branch_kind_start_idx; photos by provider_photos_branch_idx. No locks.
    def show
      @provider = Provider.find(params[:provider_id])
      @branch = @provider.branches.find_by(id: params[:id])
      return head(:not_found) unless @branch

      load_page
    end

    # Packages per branch (M4): the branch's own single-session prices, used when the place's packages are per branch, with
    # the coach app's validator and SaveBranchSinglePricesOrchestrator. A blank field is "not offered". Errors stay on the page.
    def update_single_prices
      prices, errors = Admin::SinglePrices.parse_params(params[:single_group_egp], params[:single_private_egp])
      return render_price_error(errors.first) if errors.any?

      input = ProviderApp::BranchSinglePricesInputValidator.call!({ id: @branch.id, groupPiastres: prices[:group], privatePiastres: prices[:private] })
      ProviderApp::SaveBranchSinglePricesOrchestrator.call(provider_id: @provider.id, input: input)
      redirect_to admin_provider_branch_path(@provider, @branch), notice: "Single-session prices saved."
    rescue ApiError => e
      render_price_error(PRICE_ERRORS.fetch(e.message, "Couldn't save the prices. Try again."))
    end

    def edit
      b = @branch
      @form = { name: b.name, description: b.description, governorate: b.governorate, area: b.area,
                session_minutes: b.session_minutes, pool_features: b.pool_features, **TEXT_FIELDS.index_with { b[_1] } }
    end

    def update
      attrs = parse_form(require_name: true, clear_description: true)
      ProviderApp::BranchParams.check_unique_name!(@provider, attrs[:name], except: @branch) if @branch.status == "active"
      @branch.update!(attrs)
      redirect_to admin_provider_tab_path(@provider, "branches"), notice: "Branch saved."
    rescue ApiError => e
      render_invalid(:edit, e)
    end

    def hide
      unpublished = ProviderApp::BranchHiding.hide!(@provider, @branch) unless @branch.status == "hidden"
      redirect_to admin_provider_tab_path(@provider, "branches"),
                  notice: unpublished ? "Branch hidden. Its weekly slots were unpublished." : "Branch hidden."
    rescue ApiError
      redirect_to admin_provider_tab_path(@provider, "branches"), alert: "Can't hide the only active branch."
    end

    def restore
      ProviderApp::BranchHiding.open!(@provider, @branch)
      redirect_to admin_provider_tab_path(@provider, "branches"), notice: "Branch restored."
    rescue ApiError
      redirect_to admin_provider_tab_path(@provider, "branches"), alert: FIELD_ERRORS[:duplicate_name]
    end

    PRICE_ERRORS = { "validation failed" => "Prices must be between EGP 0.01 and EGP 1,000,000, or blank.",
                     "not found" => "Branch not found.", "changed, try again" => "The branch changed meanwhile. Try again." }.freeze

    private

    # What the branch page shows.
    def load_page
      @editable = Admin::ProviderEditing.editable?(@provider)
      @photos = ProviderApp::ProviderPhotos.of(@provider, @branch).to_a
      @rules = AvailabilityRule.where(provider_id: @provider.id, branch_id: @branch.id).includes(:coach, :sport).order(:weekday, :start_time).to_a
      @next_sessions = SessionSlot.where(provider_id: @provider.id, branch_id: @branch.id, status: "open").where("starts_at >= ?", Time.current)
                                  .includes(:coach).order(:starts_at).limit(5).to_a
    end

    def render_price_error(message)
      @price_error = message
      @price_form = { group: params[:single_group_egp].to_s, private: params[:single_private_egp].to_s }
      load_page
      render :show, status: :unprocessable_entity
    end

    def load_provider
      @provider = Provider.find(params[:provider_id])
      Admin::ProviderEditing.check!(@provider)
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_tab_path(@provider, "branches"), alert: e.message
    end

    def load_branch
      @branch = @provider.branches.find_by(id: params[:id])
      redirect_to admin_provider_tab_path(@provider, "branches"), alert: "Branch not found." unless @branch
    end

    def form_params
      raw = params[:branch]
      (raw.is_a?(ActionController::Parameters) ? raw : ActionController::Parameters.new)
        .permit(:name, :description, :governorate, :area, :session_minutes, *TEXT_FIELDS, pool_features: [])
    end

    def render_invalid(template, error)
      @form = form_params.to_h.symbolize_keys
      @error = FIELD_ERRORS.fetch(error.field, INVALID)
      render template, status: :unprocessable_entity
    end

    # Runs the app's BranchParams validation. A blank governorate or area is an error (the admin
    # always sets both). BranchParams rejects an empty description, so on update a blank one is cleared to nil here.
    def parse_form(require_name:, clear_description:)
      p = form_params
      CoachApp::Input.invalid!(:area) if p[:governorate].blank? || p[:area].blank?

      hash = { name: p[:name].to_s, governorate: p[:governorate].to_s, area: p[:area].to_s,
               sessionMinutes: integer(p[:session_minutes]) }
      hash[:description] = p[:description].to_s if p[:description].present?
      # Only what the form sent, so a page opened before this field existed clears nothing.
      TEXT_FIELDS.each { |f| hash[f.to_s.camelize(:lower)] = p[f].to_s.gsub("\r\n", "\n") if p.key?(f) }
      hash[:poolFeatures] = Array(p[:pool_features]).compact_blank if p.key?(:pool_features)
      attrs = ProviderApp::BranchParams.parse(hash.with_indifferent_access, require_name: require_name)
      attrs[:description] = nil if clear_description && p[:description].blank?
      attrs
    end
  end
end
