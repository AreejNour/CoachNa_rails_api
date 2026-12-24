module Admin
  # An admin adds, edits and removes the coaches of an academy. Every data rule lives in
  # ProviderApp::AcademyCoaches; this controller converts the form and turns its ApiErrors into form errors.
  class ProviderCoachesController < BaseController
    INVALID = "Check the values: name 1-100 characters, a valid phone, 1 to #{ProviderApp::Sports::MAX} sports, " \
              "and pick at least one branch.".freeze

    ERRORS = {
      "phone already registered" => "Phone already registered.",
      "sport not in academy" => "Choose the coach's sports from the academy's sports.",
      "coach has slots at this branch" => "This coach still has weekly slots at a branch you un-ticked. " \
                                          "Remove those slots first."
    }.freeze

    # Filled with the counts a "sport in use" refusal carries.
    SPORT_IN_USE = "Clients still use a sport you are removing: %<sessions>d booked upcoming sessions and " \
                   "%<packages>d active packages. Keep the sport until they are done.".freeze

    FIELD_ERRORS = {
      name: "The coach name must be 1-100 characters.",
      phone: "Enter a valid phone number.",
      sports: "Choose at least one sport (up to #{ProviderApp::Sports::MAX}) from the list.",
      branches: "Pick at least one branch of this academy.",
      gender: "Choose man or woman.",
      details: "Years of experience must be a whole number from 0 to #{ProviderApp::CoachDetails::MAX_YEARS}."
    }.freeze

    Service = ProviderApp::AcademyCoaches

    before_action :load_provider
    before_action :load_coach, only: %i[edit update remove]

    def new
      @form = { country: "EG" }
    end

    def create
      coach = Service.add!(@provider, name: form_params[:name].to_s, phone: CoachApp::Input.field(:phone) { CoachApp::Input.phone(form_params[:phone], form_params[:country]) },
                                      sports: Array(form_params[:sports]), branch_ids: branch_ids_for_add,
                                      details: Admin::CoachDetailsForm.given(form_params), app_access: app_access_given)
      notice = if !coach.app_access?
        "Coach added without the app: they get no invite and can't sign in. Their notices go to the owner."
      elsif coach.invite_sms_sent
        "Coach added. We sent them a WhatsApp message; they activate in the coach app with “Activate my account”."
      else
        "Coach added, but the invite WhatsApp message could not be sent. They can still activate in the coach app with “Activate my account”; add them again to resend."
      end
      # The decision is still to make, so it is the next page.
      redirect_to admin_coach_approval_path(coach), notice: notice
    rescue ApiError => e
      render_invalid(:new, e)
    end

    def edit
      @form = { name: @coach.name, sports: @coach.sport_keys, also_coaches: @coach.coaches ? "1" : "0",
                gender: @coach.gender, experience_years: ProviderApp::CoachDetails.experience_years(@coach),
                languages: @coach.languages, app_access: @coach.app_access? ? "1" : "0",
                branch_ids: ProviderApp::CoachBranches.active_ids_by_member([ @coach ])[@coach.id] || [] }
    end

    def update
      Service.update!(@provider, @coach, name: form_params[:name].to_s, sports: sports_for_update,
                                         coaches: coaches_for_update, branch_ids: branch_ids_for_update,
                                         details: Admin::CoachDetailsForm.given(form_params),
                                         app_access: @coach.is_owner ? Service::KEEP : app_access_given(Service::KEEP))
      redirect_to admin_provider_tab_path(@provider, "coaches"), notice: "Coach saved."
    rescue ApiError => e
      render_invalid(:edit, e)
    end

    def remove
      Service.remove!(@provider, @coach)
      redirect_to admin_provider_tab_path(@provider, "coaches"), notice: "Coach removed. Their weekly slots were unpublished."
    rescue ApiError => e
      if e.message == "coach has booked sessions"
        redirect_to admin_provider_coach_reassign_path(@provider, @coach.id), alert: remove_alert(e)
      else
        redirect_to admin_provider_tab_path(@provider, "coaches"), alert: remove_alert(e)
      end
    end

    private

    def remove_alert(error)
      case error.message
      when "cannot remove the owner" then "The owner can't be removed."
      when "coach has booked sessions"
        count = error.extra[:count].to_i
        "This coach still has #{count} booked upcoming #{count == 1 ? 'session' : 'sessions'}. " \
          "Reassign or cancel them first."
      when "sport in use" then format(SPORT_IN_USE, sessions: error.extra[:sessions].to_i, packages: error.extra[:packages].to_i)
      else "Couldn't remove the coach."
      end
    end

    def load_provider
      @provider = Provider.find(params[:provider_id])
      Admin::ProviderEditing.check!(@provider)
      redirect_to admin_provider_tab_path(@provider, "coaches"), alert: "Only academies have coaches." unless @provider.kind == "academy"
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_tab_path(@provider, "coaches"), alert: e.message
    end

    def load_coach
      @coach = @provider.gym_users.current.find_by(id: params[:id])
      redirect_to admin_provider_tab_path(@provider, "coaches"), alert: "Coach not found." unless @coach
    end

    def form_params
      raw = params[:coach]
      (raw.is_a?(ActionController::Parameters) ? raw : ActionController::Parameters.new)
        .permit(:name, :phone, :country, :sports_given, :also_coaches, :gender, :experience_years, :app_access,
                sports: [], branch_ids: [], languages: [])
    end

    # The "Can use the app" box (A2): a hidden 0 comes first, so an unticked box says false. A form without it: true for a new
    # coach (the default), and the access as it is for an edit (review M4).
    def app_access_given(missing = true) = form_params[:app_access].nil? ? missing : form_params[:app_access] == "1"

    def single_branch?
      @provider.branches.active.count <= 1
    end

    # A one-branch academy sends nothing (the service assigns the only branch).
    def branch_ids_for_add
      single_branch? ? nil : Array(form_params[:branch_ids])
    end

    # One-branch academy: nothing is asked, but a member who will be coaching must sit at the only branch
    # (an owner created as non-coaching has no row yet). assign! is a no-op for an already-assigned branch.
    def branch_ids_for_update
      return Array(form_params[:branch_ids]) unless single_branch?

      only_id = @provider.branches.active.pick(:id)
      only_id && coaching_after_update? ? [ only_id ] : Service::KEEP
    end

    def coaching_after_update?
      flag = coaches_for_update
      flag == Service::KEEP ? @coach.coaches : flag
    end

    def sports_for_update
      form_params.key?(:sports) || form_params[:sports_given].present? ? Array(form_params[:sports]) : Service::KEEP
    end

    def coaches_for_update
      return Service::KEEP unless @coach.is_owner && form_params.key?(:also_coaches)

      form_params[:also_coaches] == "1"
    end

    def render_invalid(template, error)
      @form = form_params.to_h.symbolize_keys
      @error = if error.message == "sport in use" then format(SPORT_IN_USE, **error.extra)
      else ERRORS.fetch(error.message) { FIELD_ERRORS.fetch(error.field, INVALID) }
      end
      render template, status: :unprocessable_entity
    end
  end
end
