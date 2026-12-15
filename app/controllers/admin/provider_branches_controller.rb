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
      what_to_bring: "What to bring can be up to #{ProviderApp::BranchParams::BRING_MAX} characters."
    }.freeze

    # Optional texts: a blank one is saved as empty.
    TEXT_FIELDS = (ProviderApp::BranchParams::ADDRESS_FIELDS + %i[directions what_to_bring]).freeze

    before_action :load_provider
    before_action :load_branch, only: %i[edit update hide restore]

    def new
      @branch = @provider.branches.new
      @form = { session_minutes: 60 }
    end

    def create
      attrs = parse_form(require_name: true, clear_description: false)
      ProviderApp::BranchParams.check_unique_name!(@provider, attrs[:name])
      Branch.transaction do
        @provider.branches.create!(attrs.merge(status: "active"))
        ProviderApp::CoachBranches.assign_only!(@provider)
      end
      redirect_to admin_provider_path(@provider), notice: "Branch added."
    rescue ApiError => e
      @branch = @provider.branches.new
      render_invalid(:new, e)
    end

    def edit
      b = @branch
      @form = { name: b.name, description: b.description, governorate: b.governorate, area: b.area,
                session_minutes: b.session_minutes, **TEXT_FIELDS.index_with { b[_1] } }
    end

    def update
      attrs = parse_form(require_name: true, clear_description: true)
      ProviderApp::BranchParams.check_unique_name!(@provider, attrs[:name], except: @branch) if @branch.status == "active"
      @branch.update!(attrs)
      redirect_to admin_provider_path(@provider), notice: "Branch saved."
    rescue ApiError => e
      render_invalid(:edit, e)
    end

    def hide
      if @branch.status != "hidden"
        if @provider.branches.active.where.not(id: @branch.id).none?
          return redirect_to admin_provider_path(@provider), alert: "Can't hide the only active branch."
        end

        unpublished = hide_and_unpublish
      end
      redirect_to admin_provider_path(@provider),
                  notice: unpublished ? "Branch hidden. Its weekly slots were unpublished." : "Branch hidden."
    end

    def restore
      begin
        ProviderApp::BranchParams.check_unique_name!(@provider, @branch.name, except: @branch)
      rescue ApiError
        return redirect_to admin_provider_path(@provider), alert: FIELD_ERRORS[:duplicate_name]
      end
      @branch.update!(status: "active")
      redirect_to admin_provider_path(@provider), notice: "Branch restored."
    end

    private

    # A hidden branch takes no bookings: its weekly rules stop publishing and their future unbooked
    # open slots go (booked ones stay). Restoring does not republish. Returns true when a rule was unpublished.
    def hide_and_unpublish
      unpublished = false
      Branch.transaction do
        ProviderApp::SlotGenerator.lock_upcoming!(@provider)
        @branch.update!(status: "hidden")
        ProviderApp::CoachBranches.assign_only!(@provider)
        rules = @provider.availability_rules.where(branch_id: @branch.id)
        unpublished = rules.where(published: true).exists?
        rules.find_each { |rule| ProviderApp::SlotGenerator.purge_future_open(rule) }
        rules.update_all(published: false, updated_at: Time.current)
      end
      unpublished
    end

    def load_provider
      @provider = Provider.find(params[:provider_id])
      Admin::ProviderEditing.check!(@provider)
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_path(@provider), alert: e.message
    end

    def load_branch
      @branch = @provider.branches.find_by(id: params[:id])
      redirect_to admin_provider_path(@provider), alert: "Branch not found." unless @branch
    end

    def form_params
      raw = params[:branch]
      (raw.is_a?(ActionController::Parameters) ? raw : ActionController::Parameters.new)
        .permit(:name, :description, :governorate, :area, :session_minutes, *TEXT_FIELDS)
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
      attrs = ProviderApp::BranchParams.parse(hash.with_indifferent_access, require_name: require_name)
      attrs[:description] = nil if clear_description && p[:description].blank?
      attrs
    end
  end
end
