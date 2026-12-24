module Admin
  # An admin manages a provider's sessions: lists them with their clients (and added ones nobody is in yet) and can move one to another time
  # (with another coach or branch), give it to another coach (academies), or cancel it, booked or not (booked clients get it back).
  # Every rule and client notification lives in
  # ProviderApp::CancelSessionOrchestrator / MoveSessionOrchestrator / GiveSessionOrchestrator / FinishSessionOrchestrator (shared with the coach app);
  # this controller scopes the slot to the provider in the URL, renders the forms and turns ApiErrors into
  # form errors.
  class ProviderSessionsController < BaseController
    ZONE = ProviderApp::ScheduleTime::ZONE
    START_TIMES = (6..22).flat_map { |h| [ format("%02d:00", h), format("%02d:30", h) ] }.push("23:00").freeze
    LIST_DAYS = 90

    before_action :load_provider
    before_action :load_slot, except: %i[index new create]
    before_action :require_not_deactivated, only: %i[new create time update_time coach update_coach add_coach]
    before_action :require_schedulable, only: %i[new create]
    before_action :require_changeable, only: %i[time update_time coach update_coach add_coach cancel confirm_cancel]
    before_action :require_academy, only: %i[coach update_coach add_coach]

    helper_method :cairo, :slot_when, :return_to_param, :leaving_param, :can_add?, :hidden_branch?, :kind_text

    def index
      @recent = params[:range] == "recent"
      @coaches = @provider.kind == "academy" ? @provider.gym_users.coaching.order(Arel.sql("is_owner DESC"), :created_at).to_a : []
      @coach = @coaches.find { |c| c.id == params[:coach] }
      loaded = ProviderApp::SessionListContext.load(provider_id: @provider.id, window: ProviderApp::SessionListInputValidator.window(LIST_DAYS),
                                                    coach_id: @coach&.id, added: true)
      @sessions = ProviderApp::SessionListDto.new(loaded).as_json[:sessions].select { |s| s[:past] == @recent }
      @sessions = @sessions.reverse if @recent
    end

    # Add a one-off session: the form on GET (the side box recomputes from the chosen type/audience, no JS),
    # and a private session can be booked straight in for one client.
    def new
      @form = new_form(params[:session])
      load_new
    end

    def create
      @form = new_form(params[:session])
      result = ProviderApp::SessionCreate.call(provider: @provider, attrs: new_attrs(@form), created_by: current_admin,
                                               client_id: @form[:client_id].presence)
      notice = if result[:booked_client_id]
        "Session added and booked for #{result[:booked_name]}."
      elsif hidden_branch?(result[:slot].branch)
        "Session added. The branch #{result[:slot].branch.name} is hidden: clients can't see this session until you open the branch, so nobody was told."
      else
        "Session added. #{result[:notified]} #{'client'.pluralize(result[:notified])} told."
      end
      redirect_to admin_provider_session_path(@provider, result[:slot].id), notice: notice
    rescue ApiError => e
      load_new
      picked = @coaches.find { |c| c.id == @form[:coach_id] } || @owner
      @error = message_for(e, coach_name: picked&.name)
      render :new, status: :unprocessable_entity
    end

    # One session: its clients, what they said and the attendance marks (the admin can mark once it started), and
    # how to change it while it is ahead.
    def show
      slot = @provider.session_slots.includes(:branch, :coach, bookings: %i[client child]).find(@slot.id)
      @session = ProviderApp::SessionList.json(slot, ProviderApp::SessionList.stand_in(@provider)) # A4: nobody at an academy
      @can_mark = @slot.starts_at <= Time.current && @slot.status != "cancelled"
    end

    def mark
      booking = @slot.bookings.find_by(id: params[:booking_id])
      return head(:not_found) unless booking

      Admin::AttendanceMark.call(slot: @slot, booking: booking, attendance: params[:attendance].to_s)
      redirect_to admin_provider_session_path(@provider, @slot.id), notice: "Attendance saved."
    rescue ApiError => e
      redirect_to admin_provider_session_path(@provider, @slot.id), alert: mark_error(e)
    end

    def time
      @form = { date: cairo(@slot.starts_at).strftime("%Y-%m-%d"), time: cairo(@slot.starts_at).strftime("%H:%M"), note: "",
                coach_id: current_coach&.id.to_s, branch_id: @slot.branch_id }
      load_time
    end

    # Moves the session. When some clients can't come then, the page says so first and asks again.
    def update_time
      @form = form_params(:date, :time, :note, :coach_id, :branch_id, :confirm)
      to = { starts_at: starts_at_from(@form), coach_id: @form[:coach_id].presence, branch_id: @form[:branch_id].presence }
      check = ProviderApp::CheckMoveOrchestrator.call(provider: @provider, input: ProviderApp::MoveSessionInputValidator.call!(session_id: @slot.id, **to))
      # What was agreed to: this time, coach and branch, with this many clients left out.
      agreed = [ *to.values, check[:packageEnds], check[:busy] ].join("|")
      if check[:packageEnds] + check[:busy] > 0 && @form[:confirm] != agreed
        @cant_come = check
        @agree = agreed
        load_time
        return render(:time, status: :unprocessable_entity)
      end

      input = ProviderApp::MoveSessionInputValidator.call!(session_id: @slot.id, note: @form[:note], **to)
      result = ProviderApp::MoveSessionOrchestrator.call(provider: @provider, by: current_admin, input: input)
      redirect_to return_path, notice: "Session moved. #{clients_told(result.notified)}#{asked_to_choose(result.people)}"
    rescue ApiError => e
      @slot.reload # it may have changed since the form was opened
      load_time
      @error = message_for(e, coach_name: @busy_name)
      render :time, status: :unprocessable_entity
    end

    def coach
      @form = { coach_id: "", note: "" }
      load_candidates
    end

    def update_coach
      @form = form_params(:coach_id, :note)
      input = ProviderApp::GiveSessionInputValidator.call!(session_id: @slot.id, coach_id: @form[:coach_id], note: @form[:note])
      result = ProviderApp::GiveSessionOrchestrator.call(provider: @provider, by: current_admin, input: input, starts_at: @slot.starts_at)
      redirect_to return_path, notice: "Coach changed. #{clients_told(result.notified)}"
    rescue ApiError => e
      @slot.reload # it may have changed since the form was opened
      load_candidates
      picked = @candidates.find { |c| c[:id] == @form[:coach_id] }
      @error = message_for(e, coach_name: picked && picked[:name])
      render :coach, status: :unprocessable_entity
    end

    # A4: adds a new coach (name, gender, phone; the session's sport and branch, app access and the invite) and puts them on the
    # session, with the owner's validator and orchestrator.
    def add_coach
      raw = params[:new_coach]
      @new_coach = (raw.is_a?(ActionController::Parameters) ? raw : ActionController::Parameters.new).permit(:name, :gender, :phone, :country).to_h.symbolize_keys
      input = ProviderApp::NewCoachInputValidator.call!(session_id: @slot.id, params: @new_coach)
      result = ProviderApp::AddCoachToSessionOrchestrator.call(provider: @provider, by: current_admin, input: input, starts_at: @slot.starts_at)
      redirect_to return_path, notice: "#{result.coach.name} was added, invited and put on this session. #{clients_told(result.notified)}"
    rescue ApiError => e
      @slot.reload
      @form = { coach_id: "", note: "" }
      load_candidates
      @add_error = if e.status == 400 && e.message != "invalid coach" then "Fill in the name, choose a gender and give a valid phone number."
      elsif e.message.start_with?("This phone") then e.message
      elsif e.message == "phone already registered" then "This phone number is already registered."
      else message_for(e)
      end
      render :coach, status: :unprocessable_entity
    end

    # Marks a session that has started as finished, as its coach would (ProviderApp::FinishSessionOrchestrator, finished_by 'admin');
    # its clients are asked whether they came.
    def finish
      input = ProviderApp::FinishSessionInputValidator.call!(session_id: @slot.id)
      result = ProviderApp::FinishSessionOrchestrator.call(provider: @provider, by: current_admin, input: input)
      redirect_to admin_provider_session_path(@provider, @slot.id), notice: "Session marked as finished. #{result.notified == 1 ? "1 client was" : "#{result.notified} clients were"} asked."
    rescue ApiError => e
      redirect_to admin_provider_session_path(@provider, @slot.id), alert: finish_error(e)
    end

    def cancel
      @form = { reason: "" }
      load_cancel
    end

    def confirm_cancel
      @form = form_params(:reason)
      input = ProviderApp::CancelSessionInputValidator.call!(session_id: @slot.id, reason: @form[:reason], leaving: leaving_param.present?)
      result = ProviderApp::CancelSessionOrchestrator.call(provider: @provider, by: current_admin, input: input)
      redirect_to return_path, notice: "Session cancelled. #{clients_told(result.notified)}"
    rescue ApiError => e
      @slot.reload # it may have changed since the form was opened
      @error = message_for(e)
      load_cancel
      render :cancel, status: :unprocessable_entity
    end

    private

    def cairo(time) = time.in_time_zone(ZONE)

    # "Tue 15 Dec, 18:00" in Cairo time.
    def slot_when(time) = cairo(time).strftime("%a %-d %b, %H:%M")

    # C: an open weekly time's session has no kind until its first booking decides it.
    def kind_text(kind) = { "group" => "Group", "private" => "Private" }.fetch(kind.to_s, "Open (the first booking decides)")

    def load_provider
      @provider = Provider.find(params[:provider_id])
      Admin::ProviderEditing.check!(@provider, sessions: true)
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_path(@provider), alert: e.message
    end

    # Only this provider's slots: another provider's slot id in the URL is a 404.
    def load_slot
      @slot = @provider.session_slots.includes(:branch).find_by(id: params[:slot_id])
      head :not_found unless @slot
    end

    # A deactivated provider's sessions can only be cancelled.
    def require_not_deactivated
      return unless @provider.status == "deactivated"

      redirect_to admin_provider_sessions_path(@provider), alert: "This provider is deactivated: sessions can only be cancelled."
    end

    # Same gate as the coach app's schedule edits: only incomplete or approved providers get new sessions.
    def can_add? = Provider::SCHEDULABLE_STATUSES.include?(@provider.status)

    def require_schedulable
      return if can_add?

      redirect_to admin_provider_sessions_path(@provider),
                  alert: "This provider is #{@provider.status.humanize.downcase}, so you can't add sessions."
    end

    # Where to go after an action (and the hidden field the forms carry): the page it came from, if in /admin.
    def return_to_param = safe_admin_return_to(params[:return_to])

    # The coach being removed, when this is one of their sessions (the link on the Reassign page carries it).
    def leaving_param
      params[:leaving] if @provider.kind == "academy" && @provider.status != "deactivated" && @slot&.coach_id && params[:leaving] == @slot.coach_id
    end

    def return_path = return_to_param || admin_provider_sessions_path(@provider)

    def finish_error(error)
      case error.message
      when "session not started" then "This session hasn't started yet, so it can't be marked as finished."
      when "session not open" then "This session was cancelled."
      else "Couldn't mark the session as finished. Try again."
      end
    end

    def mark_error(error)
      case error.message
      when "session not started" then "This session hasn't started yet, so attendance can't be marked."
      when "session cancelled" then "This session was cancelled."
      when "booking not booked" then "That booking is no longer booked."
      else "Couldn't save the attendance."
      end
    end

    NEW_KEYS = %i[branch_id coach_id kind date start end capacity audience sport client_id].freeze

    def new_form(raw)
      defaults = { branch_id: @provider.branches.order(:created_at).first&.id.to_s, coach_id: "", kind: "group",
                   date: (Time.current + 1.day).in_time_zone(ZONE).strftime("%Y-%m-%d"), start: "18:00", end: "19:00",
                   capacity: "10", audience: ProviderApp::ProviderAudience.default_for(@provider), sport: "", client_id: "" }
      return defaults unless raw.is_a?(ActionController::Parameters)

      permitted = raw.permit(*NEW_KEYS)
      defaults.to_h { |k, v| [ k, permitted.key?(k) ? permitted[k].to_s.strip : v ] }
    end

    # The SlotParams input (so branch/coach/kind/time validation is the coach app's): private ignores places.
    def new_attrs(form)
      group = form[:kind] == "group"
      capacity = group ? Integer(form[:capacity], 10, exception: false) : 1
      attrs = ProviderApp::SlotParams.parse(
        { branchId: form[:branch_id], coachId: (@provider.kind == "academy" ? form[:coach_id] : nil), kind: form[:kind],
          startsAt: starts_at_from(date: form[:date], time: form[:start]), endsAt: starts_at_from(date: form[:date], time: form[:end]),
          capacity: capacity, audience: form[:audience], sport: form[:sport] }, provider: @provider)
      attrs.merge(audience: ProviderApp::ProviderAudience.for_session(@provider, attrs[:audience]))
    end

    # A session can be added there, with a warning: clients don't see a hidden branch. Gyms keep the form they had.
    def hidden_branch?(branch) = @provider.kind != "gym" && branch&.status == "hidden"

    def load_new
      @branches = @provider.branches.order(:created_at).to_a
      @owner = @provider.gym_users.find_by(is_owner: true)
      @coaches = @provider.kind == "academy" ? @provider.gym_users.coaching.order(Arel.sql("is_owner DESC"), :created_at).to_a : []
      kind = ProviderApp::SlotParams::KINDS.include?(@form[:kind]) ? @form[:kind] : "group"
      @audience_locked = ProviderApp::ProviderAudience.only(@provider).present?
      @audience = @provider.audiences.include?(@form[:audience]) ? @form[:audience] : ProviderApp::ProviderAudience.default_for(@provider)
      @kind = kind
      taught = ProviderApp::SessionSport.choices(@provider, (@form[:coach_id].presence if @provider.kind == "academy"))
      asked = Sport.find_by(key: @form[:sport])&.id if @form[:sport].present? # the preview only: an unknown key is no sport
      sport = taught.include?(asked) ? asked : (taught.first if taught.one?)
      starts_at = starts_at_from(date: @form[:date], time: @form[:start]).presence
      covering = [ Time.current, (Time.iso8601(starts_at) if starts_at) ].compact.max
      @at_hidden = hidden_branch?(@branches.find { |b| b.id == @form[:branch_id] })
      @preview = ProviderApp::SessionAudienceClients.preview(provider: @provider, kind: kind, audience: @audience, now: covering, sport: sport)
      @private_clients = ProviderApp::SessionAudienceClients.private_clients(provider: @provider, audience: @audience, now: covering, sport: sport)
    end

    def require_changeable
      return if @slot.status == "open" && @slot.starts_at > Time.current

      redirect_to admin_provider_sessions_path(@provider), alert: "That session has started or is no longer open, so it can't be changed."
    end

    def require_academy
      head :not_found unless @provider.kind == "academy"
    end

    # A4: at an academy a session with no coach has none yet ("to be chosen"); a private coach's is the owner.
    def current_coach = @slot.coach || ProviderApp::SessionList.stand_in(@provider)

    # The change-time form: who can run it, where, and when the chosen coach isn't free.
    def load_time
      current = current_coach
      @coach_name = current&.name
      @booked = ProviderApp::MoveClients.bookings(@slot).exists?
      others = @provider.kind == "academy" ? ProviderApp::SessionCoachChange.candidate_scope(@provider, @slot, current).order(:name).to_a : []
      @coaches = [ current, *others ].compact
      @branches = [ @slot.branch, *@provider.branches.active.where.not(id: @slot.branch_id).order(:created_at) ]
      chosen = @coaches.find { |c| c.id == @form[:coach_id] } || current
      @busy_name = chosen&.name
      @busy = ProviderApp::SessionReschedule.busy(slot: @slot, coach_id: chosen&.id || ProviderApp::SessionReschedule::KEEP)
    end

    def load_cancel
      @coach_name = current_coach&.name
      @booked = ProviderApp::MoveClients.bookings(@slot).exists?
    end

    def load_candidates
      @candidates = ProviderApp::SessionCoachChange.candidates(provider: @provider, slot: @slot)
    end

    def form_params(*keys)
      raw = params[:session]
      permitted = (raw.is_a?(ActionController::Parameters) ? raw : ActionController::Parameters.new).permit(*keys)
      keys.to_h { |k| [ k, permitted[k].to_s.strip ] }
    end

    # The form's Cairo date + "HH:MM" as an ISO 8601 string with the zone offset; garbage becomes "" (invalid time).
    def starts_at_from(form)
      time = form[:time].to_s[0, 5]
      return "" unless form[:date].to_s.match?(/\A\d{4}-\d\d-\d\d\z/) && time.match?(/\A\d\d:\d\d\z/)

      ZONE.parse("#{form[:date]} #{time}")&.iso8601.to_s
    rescue ArgumentError
      ""
    end

    def clients_told(count)
      count.zero? ? "No clients were booked." : "#{count} #{'client'.pluralize(count)} notified."
    end

    # " 2 can't come then and were asked to choose another time.", or nothing.
    def asked_to_choose(people)
      left = people.count { |person| !person.moved? }
      " #{left} can't come then and #{left == 1 ? 'was' : 'were'} asked to choose another time." if left.positive?
    end

    def message_for(error, coach_name: nil)
      case error.message
      when "session already started" then "This session has already started."
      when "session not open" then "This session is no longer open."
      when "new time required" then "Clients are booked. Choose a new time for the session instead."
      when "not a leaving coach" then "Only the sessions of a coach being removed can be cancelled without a new time."
      when "note too long" then "The note is too long (#{ProviderApp::SessionReschedule::MAX_NOTE} characters at most)."
      when "reason too long" then "The reason is too long (#{ProviderApp::SessionCancellation::MAX_REASON} characters at most)."
      when "invalid time" then "Pick a different time, up to 30 days from now: at least 24 hours ahead when clients are booked, otherwise 1 hour."
      when "validation failed" then "Check the date, times and places: it must end after it starts and places must be a whole number."
      when "session must start in the future" then "The session must start in the future."
      when "session too soon" then "A session must start at least 1 hour from now."
      when "session too far" then "You can add sessions up to 30 days ahead."
      when "sport required" then "#{coach_name.presence || 'This coach'} teaches several sports. Choose the sport of this session."
      when "sport not taught" then "#{coach_name.presence || 'This coach'} doesn't teach that sport."
      when "branch not found" then "Choose one of the listed branches."
      when "coach not at this branch" then "That coach is not assigned to this branch."
      when "coach not found" then "Choose one of the listed coaches."
      when "coach not approved" then "#{coach_name.presence || 'This coach'} isn't approved yet, so no client can be booked. Add the session without a client, or approve the coach first."
      when "client only for private sessions" then "Only a private session can be booked for a client."
      when "client busy" then "That client already has a session at this time. Pick another time or another client."
      when "client cannot be booked" then "That client can't be booked: they need an active private package here with sessions left that ends after this session, and the session must suit them."
      when "invalid coach" then "Choose one of the listed coaches."
      when "coach busy"
        conflict = error.extra[:conflict]
        who = coach_name.presence || "The coach"
        conflict ? "#{who} is busy then: session at #{conflict[:branchName]}, #{slot_when(Time.iso8601(conflict[:startsAt]))}." : "#{who} is busy then."
      else "That change couldn't be saved. Check the details and try again."
      end
    end
  end
end
