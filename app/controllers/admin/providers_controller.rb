module Admin
  class ProvidersController < BaseController
    STATUSES = Provider::STATUSES
    AUDIENCE_LABELS = Admin::ProviderScheduleController::AUDIENCE_LABELS
    BRANCH_PRICES_ALERT = "Prices are set for each branch now: see Branches.".freeze
    # The packages setting's refusals, in the admin's words.
    PACKAGES_BY_ALERTS = { "validation failed" => "Choose one of the two choices.", "Remove your packages first." => "Remove the packages first.",
                           "changed, try again" => "The academy changed meanwhile. Try again.",
                           "not found" => "This academy wasn't found.",
                           "not allowed" => "Only the owner or an admin can change this." }.freeze

    # Every gym/provider, optionally filtered by status and a name/phone/email search. Defaults to
    # those waiting for review first, newest submission first.
    def index
      @status = params[:status].presence_in(STATUSES)
      @kind   = params[:kind].presence_in(Provider::KINDS)
      @query  = params[:q].to_s.strip

      @counts    = Provider.group(:status).count
      @providers = Provider.includes(:gym_users, :branches).for_status(@status).search(@query.presence)
      @providers = @providers.where(kind: @kind) if @kind
      @total     = @providers.count
      @page      = [ params[:page].to_i, 1 ].max
      @providers = @providers.order(Arel.sql("profile_submitted_at DESC NULLS LAST, created_at DESC, id"))
                             .offset((@page - 1) * PER_PAGE).limit(PER_PAGE).to_a
      @row_stats = Admin::ProviderListContext.load(ids: @providers.map(&:id))
    end

    def new
      @kind = params[:kind].presence_in(Admin::ProviderCreation::KINDS) || "trainer"
      @form = { branches: { "0" => {} } }
    end

    def create
      attrs = params[:provider].is_a?(ActionController::Parameters) ? params[:provider] : ActionController::Parameters.new
      provider = Admin::ProviderCreation.call(admin: current_admin, params: attrs)
      redirect_to admin_provider_path(provider), notice: "#{helpers.provider_kind_label(provider)} created and approved. #{invite_note(provider.owner.invite_sms_sent)}"
    rescue Admin::ProviderCreation::Invalid => e
      @errors = e.errors + [ "Choose the files again." ]
      @kind = attrs[:kind].to_s.presence_in(Admin::ProviderCreation::KINDS) || "trainer"
      @form = attrs.permit(:name, :owner_name, :phone, :country, :email, :owner_coaches,
                           :commission, :people_of_determination, :single_group_egp, :single_private_egp, :certification_name, :certification_issuer, audiences: [], sports: [], owner_sports: [],
                           branches: [ :name, :governorate, :area ]).to_h
      render :new, status: :unprocessable_entity
    end

    PER_PAGE = 50
    TABS = %w[overview branches coaches packages photos documents settings reviews].freeze

    # One address per tab (owner decision 2026-12-24): the header for every tab, then only the chosen tab's data.
    def show
      @tab = TABS.include?(params[:tab]) ? params[:tab].to_sym : :overview
      @provider = Provider.includes(:branches, :roles, gym_users: { user_branch_roles: [ :role, :branch ] }).find(params[:id])
      @header = Admin::ProviderHeaderContext.load(provider_id: @provider.id)
      @cover = ProviderApp::ProviderPhotos.of(@provider).first
      @documents = @tab == :documents ? @provider.documents.order(:kind, :created_at) : []
      @review_gaps = @tab == :overview && @provider.status == "pending_review" ? ProviderApp::ReviewStatus.missing(@provider) : []
      @go_live_gaps = @tab == :overview && %w[pending_review approved].include?(@provider.status) && Admin::ProviderEditing::KINDS.include?(@provider.kind) ? Admin::ProviderGoLive.missing(@provider) : []
      @branch_photo_counts = @tab == :branches ? @provider.photos.where.not(branch_id: nil).group(:branch_id).count : {}
      load_overview if @tab == :overview
      @reviews = Admin::ProviderReviewsContext.for_place(provider_id: @provider.id, page: [ params[:page].to_i, 1 ].max) if @tab == :reviews
    end

    # Fixes the owner's name/phone while they are still invited.
    def update_owner
      provider = Provider.find(params[:id])
      owner = params[:owner].is_a?(ActionController::Parameters) ? params[:owner] : ActionController::Parameters.new
      Admin::ProviderEditing.check!(provider)
      old_phone = provider.owner&.phone
      updated = Admin::ProviderOwnerUpdate.call(provider: provider, name: owner[:name], phone: owner[:phone],
                                                country: owner[:country], email: owner[:email])
      # Only an owner who hasn't activated can get a new phone, and the invite went to the old one.
      invite = " #{invite_note(ProviderApp::OwnerInvite.deliver(provider))}" if updated.phone != old_phone
      redirect_to admin_provider_path(provider), notice: "Owner updated.#{invite}"
    rescue Admin::ProviderOwnerUpdate::Invalid, Admin::ProviderEditing::Error => e
      # Short values only (the flash lives in a size-limited cookie): they go back into the form.
      flash[:owner_form] = owner.to_unsafe_h.slice("name", "phone", "country", "email").transform_values { _1.to_s.first(300) } if owner
      redirect_to admin_provider_path(provider), alert: e.message
    end

    # Sends a still-invited owner the invite again (e.g. the first message was lost or the phone was fixed).
    def resend_owner_invite
      provider = Provider.find(params[:id])
      Admin::ProviderEditing.check!(provider)
      unless provider.owner&.status == "invited"
        return redirect_to(admin_provider_path(provider), alert: "The owner has already activated.")
      end

      redirect_to admin_provider_path(provider), notice: invite_note(ProviderApp::OwnerInvite.deliver(provider))
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_path(provider), alert: e.message
    end

    # Attaches a verification document for the record (approved at once, as at creation). An ID or
    # commercial registration replaces the one already there.
    def add_document
      provider = Provider.find(params[:id])
      document = Admin::ProviderDocumentUpload.call(provider: provider, params: params[:document] || {})
      redirect_to admin_provider_tab_path(provider, "documents"), notice: "#{helpers.provider_document_label(document)} added."
    rescue Admin::ProviderDocumentUpload::Invalid, Admin::ProviderEditing::Error => e
      redirect_to admin_provider_tab_path(provider, "documents"), alert: e.message
    end

    # Sets the session types the provider offers (one or more) while it can still be edited.
    def update_audience
      provider = Provider.find(params[:id])
      Admin::ProviderEditing.check!(provider)
      # The form's checkboxes carry a blank hidden value, so "none ticked" arrives and is refused.
      audiences = ProviderApp::ProviderAudience.parse(params.key?(:audiences) ? Array(params[:audiences]).map(&:to_s).compact_blank : params[:audience].to_s)
      removed = provider.audiences - audiences
      # Only a real change runs the session rewrite, so saving just the tag never touches sessions.
      changed = audiences != provider.audiences
      Provider.transaction do
        ProviderApp::ProviderAudience.set!(provider, audiences) if changed
        provider.update!(people_of_determination: params[:people_of_determination].to_s == "1")
      end
      label = audiences.map { AUDIENCE_LABELS.fetch(_1) }.join(", ")
      notice = "Who this is for: #{label}."
      notice += " Upcoming sessions without bookings were updated." if removed.any?
      notice += " Trains people of determination." if provider.people_of_determination
      redirect_to admin_provider_tab_path(provider, "settings"), notice: notice
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_tab_path(provider, "settings"), alert: e.message
    rescue ApiError => e
      # A 409 is the type change giving up after its tries (ChangePlaceAudienceOrchestrator); anything else is the list itself.
      alert = e.status == 409 ? "Sessions of this place changed while saving. Nothing was saved: try again." : "Choose who this is for"
      redirect_to admin_provider_tab_path(provider, "settings"), alert: alert
    end

    # Sets (or clears, when blank) the price of one session without a package, for group and private sessions.
    # A private coach's own details (an academy's are on each coach's page).
    def update_coach_details
      provider = Provider.find(params[:id])
      Admin::ProviderEditing.check!(provider)
      raise Admin::ProviderEditing::Error, "Open the coach to change their details." unless provider.kind == "trainer"

      form = params.fetch(:coach, {}).permit(:gender, :experience_years, languages: [])
      provider.owner.update!(ProviderApp::CoachDetails.attributes(Admin::CoachDetailsForm.given(form)))
      redirect_to admin_provider_path(provider), notice: "Coach details saved."
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_path(provider), alert: e.message
    rescue ApiError
      redirect_to admin_provider_path(provider), alert: Admin::ProviderCoachesController::FIELD_ERRORS[:details]
    end

    def update_single_prices
      provider = Provider.find(params[:id])
      Admin::ProviderEditing.check!(provider)
      prices, errors = Admin::SinglePrices.parse_params(params[:single_group_egp], params[:single_private_egp])
      return redirect_to(admin_provider_tab_path(provider, "settings"), alert: errors.first) if errors.any?

      # Review fix 3 (2026-12-24): in branch mode the prices are each branch's, so the provider's are never written. The
      # save bar can send this right after switching the setting; the condition in the same statement also covers a switch
      # made meanwhile.
      saved = provider.packages_by == "academy" &&
              Provider.where(id: provider.id, packages_by: "academy")
                      .update_all(single_group_price_piastres: prices[:group], single_private_price_piastres: prices[:private],
                                  updated_at: Time.current) == 1
      return redirect_to(admin_provider_tab_path(provider, "settings"), alert: BRANCH_PRICES_ALERT) unless saved

      redirect_to admin_provider_tab_path(provider, "settings"), notice: "Single-session prices saved."
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_tab_path(provider, "settings"), alert: e.message
    end

    # The academy's or private coach's cancellation rules: for new bookings only (each booking keeps its own copy).
    def update_cancel_rules
      provider = Provider.find(params[:id])
      Admin::ProviderEditing.check!(provider)
      yes_no = { "1" => true, "0" => false }
      provider.update!(ProviderApp::CancelRules.parse(freeHours: Integer(params[:free_hours].to_s, 10, exception: false),
                                                      lateSwitch: yes_no[params[:late_switch]], lateReturns: yes_no[params[:late_returns]]))
      redirect_to admin_provider_tab_path(provider, "settings"), notice: "Cancellation rules saved. They apply to new bookings."
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_tab_path(provider, "settings"), alert: e.message
    rescue ApiError
      redirect_to admin_provider_tab_path(provider, "settings"), alert: "Choose one of the listed options for each cancellation rule."
    end

    # A1: shows or hides an academy's coaches from clients, with the owner's validator and writer.
    def update_coach_visibility
      provider = Provider.find(params[:id])
      Admin::ProviderEditing.check!(provider)
      raise Admin::ProviderEditing::Error, "Coaches can be hidden for academies only." unless provider.kind == "academy"

      input = ProviderApp::CoachVisibilityInputValidator.call!(showCoaches: { "1" => true, "0" => false }[params[:show_coaches]])
      # A3: hiding needs the owner's own documents, as for the owner.
      unless input.show
        ProviderApp::CoachVisibilityRulesValidator.call!(ProviderApp::OwnerDocumentSetContext.missing_sports(provider_id: provider.id),
                                                         owner_coaches: ProviderApp::OwnerDocumentSetContext.owner_coaches?(provider_id: provider.id))
      end
      version = Provider.where(id: provider.id).pick(Arel.sql("xmin::text"))
      ProviderApp::CoachVisibilityWriter.save!(provider_id: provider.id, version: version, show: input.show)
      notice = input.show ? "Coaches shown to clients." : "Coaches hidden. Clients see the academy's name instead."
      redirect_to admin_provider_tab_path(provider, "settings"), notice: notice
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_tab_path(provider, "settings"), alert: e.message
    rescue ProviderApp::CoachVisibilityWriter::Changed
      redirect_to admin_provider_tab_path(provider, "settings"), alert: "The academy changed meanwhile. Try again."
    rescue ApiError => e
      redirect_to admin_provider_tab_path(provider, "settings"), alert: e.status == 409 ? e.message : "Choose whether clients see the coaches."
    end

    # A4: who an academy's timetable belongs to (per coach, per branch, per academy), with the owner's validators and orchestrator.
    def update_schedule_by
      provider = Provider.find(params[:id])
      Admin::ProviderEditing.check!(provider)
      input = ProviderApp::ScheduleByInputValidator.call!(scheduleBy: params[:schedule_by])
      ProviderApp::SaveScheduleByOrchestrator.call(provider_id: provider.id, input: input)
      redirect_to admin_provider_tab_path(provider, "settings"), notice: "Timetable saved."
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_tab_path(provider, "settings"), alert: e.message
    rescue ApiError => e
      alert = { 400 => "Choose one of the three timetables.", 409 => e.message == "academies only" ? "Timetables are chosen for academies only." : e.message }[e.status]
      redirect_to admin_provider_tab_path(provider, "settings"), alert: alert || e.message
    end

    # Packages per branch (M4): one list of packages and single prices for every branch, or each branch its own, with the
    # owner's validators and orchestrator (the coach app's rules: no packages on sale, a second branch for "per branch").
    def update_packages_by
      provider = Provider.find(params[:id])
      Admin::ProviderEditing.check!(provider)
      input = ProviderApp::PackagesByInputValidator.call!(packagesBy: params[:packages_by])
      ProviderApp::SavePackagesByOrchestrator.call(provider_id: provider.id, input: input)
      redirect_to admin_provider_tab_path(provider, "settings"), notice: "Saved."
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_tab_path(provider, "settings"), alert: e.message
    rescue ApiError => e
      redirect_to admin_provider_tab_path(provider, "settings"), alert: PACKAGES_BY_ALERTS.fetch(e.message, e.message)
    end

    # B: the children's age ranges and what each may book, with the owner's validator and orchestrator. Blank rows (the form's
    # "add a range" lines) and rows ticked "Remove" are left out; the rest replace the list. D2: `other_gender_max_age`, one
    # number field, empty = none; left out of the form = kept.
    def update_age_rules
      provider = Provider.find(params[:id])
      Admin::ProviderEditing.check!(provider)
      rows = params[:rules].is_a?(ActionController::Parameters) ? params[:rules].to_unsafe_h.values : []
      yes = ->(v) { v.to_s == "1" }
      rules = rows.reject { |r| yes.(r["remove"]) || (r["min"].to_s.strip.empty? && r["max"].to_s.strip.empty?) }.map do |r|
        { sportId: r["sport_id"].presence, min: Integer(r["min"].to_s, 10, exception: false), max: Integer(r["max"].to_s, 10, exception: false),
          private: yes.(r["private"]), group: yes.(r["group"]), withAdults: yes.(r["with_adults"]) }
      end
      given = { rules: rules }
      if params.key?(:other_gender_max_age) # a form without the field keeps the setting
        max = params[:other_gender_max_age].to_s.strip
        given[:otherGenderMaxAge] = max.empty? ? nil : (Integer(max, 10, exception: false) || max)
      end
      input = ProviderApp::AgeRulesInputValidator.call!(given)
      saved = ProviderApp::SaveAgeRulesOrchestrator.call(provider: provider, input: input)[:rules]
      redirect_to admin_provider_tab_path(provider, "settings"), notice: saved.empty? ? "Children's ages cleared: children may book Kids sessions only." : "Children's ages saved. They apply to new bookings."
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_tab_path(provider, "settings"), alert: e.message
    rescue ApiError => e
      return redirect_to(admin_provider_tab_path(provider, "settings"), alert: "Age rules are for academies and private coaches.") if e.status == 403

      alert = e.message.start_with?("Age ") ? "#{e.message}." : "Children's ages: each range from 1 to 17, youngest first, with Private or Group ticked, and a sport the place offers; children of the other gender up to an age from 1 to 12, or empty."
      redirect_to admin_provider_tab_path(provider, "settings"), alert: alert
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
      check_documents_reviewable!(provider)
      document = Admin::ProviderDocumentReview.approve!(document: provider.documents.find(params[:document_id]))
      redirect_to admin_provider_tab_path(provider, "documents"), notice: "#{helpers.provider_document_label(document)} approved."
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_tab_path(provider, "documents"), alert: e.message
    end

    # Rejects one document with a reason the coach sees in the app.
    def reject_document
      provider = Provider.find(params[:id])
      check_documents_reviewable!(provider)
      document = provider.documents.find(params[:document_id])
      Admin::ProviderDocumentReview.reject!(document: document, reason: params[:reason])
      redirect_to admin_provider_tab_path(provider, "documents"), notice: "#{helpers.provider_document_label(document)} rejected."
    rescue Admin::ProviderDocumentReview::Error, Admin::ProviderEditing::Error => e
      redirect_to admin_provider_tab_path(provider, "documents"), alert: e.message
    end

    private

    # What only the Overview tab shows: history, the deletion wait, closed accounts of the same phone, sessions needing a coach.
    def load_overview
      @status_changes = @provider.provider_status_changes.order(created_at: :desc, id: :desc).to_a
      @change_admins = AdminUser.where(id: @status_changes.filter_map(&:admin_id)).pluck(:id, :name).to_h
      # The owner's phone had an account CoachNa closed, deleted since (PhoneMark): the team should know before approving.
      mark = ProviderApp::PhoneMark.of(@provider.owner&.phone)
      @closed_before = mark ? GymUser.where(blocked_phone_mark: mark).where.not(provider_id: @provider.id).includes(:provider).order(:deleted_at).to_a : []
      @closed_status = ProviderStatusChange.where(provider_id: @closed_before.map(&:provider_id), to_status: "deleted").pluck(:provider_id, :from_status).to_h
      @deletion = deletion_wait(@provider)
      # A4: booked sessions ahead with no coach yet, as the owner's "Needs a coach" list.
      @needs_coach = @provider.kind == "academy" ? ProviderApp::NeedsCoachContext.load(provider_id: @provider.id) : []
    end

    # The owner asked to delete the account and it waits for clients: when it goes, and for whom. Nil when it doesn't wait.
    def deletion_wait(provider)
      return unless provider.deletion_requested_at && provider.status != "deleted" && (owner = provider.owner)

      loaded = ProviderApp::DeleteAccountContext.load(user_id: owner.id, now: Time.current)
      return unless loaded

      account = ProviderApp::DeleteAccountDto.new(loaded)
      plan = ProviderApp::DeletionDateService.new(account).call
      names = Client.where(id: plan.waiting.map(&:client_id) + account.seats.map(&:client_id)).pluck(:id, :full_name).to_h
      left = Subscription.where(id: plan.waiting.map(&:id)).pluck(:id, Arel.sql("sessions_total - sessions_used")).to_h
      Admin::DeletionWaitDto.new(plan, seats: account.seats, names: names, left: left)
    end

    # A rejected or deactivated provider's documents are closed: their review no longer means anything.
    def check_documents_reviewable!(provider)
      return unless Admin::ProviderEditing::BLOCKED_STATUSES.include?(provider.status)

      raise Admin::ProviderEditing::Error, "This #{helpers.provider_kind_label(provider).downcase} is #{provider.status}; its documents can't be reviewed."
    end

    def invite_note(sent)
      if sent
        "We sent the owner a WhatsApp message to activate in the coach app with “Activate my account”."
      else
        "The invite WhatsApp message could not be sent; use “Resend invite” or tell the owner to tap “Activate my account” in the coach app."
      end
    end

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
