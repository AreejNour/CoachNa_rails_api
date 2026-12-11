module Admin
  # An admin manages a provider's sessions: lists them with their clients and can cancel one, move it to
  # another time, or (academies) give it to another coach. Every rule and client notification lives in
  # ProviderApp::SessionCancellation / SessionReschedule / SessionCoachChange (shared with the coach app);
  # this controller scopes the slot to the provider in the URL, renders the forms and turns ApiErrors into
  # form errors.
  class ProviderSessionsController < BaseController
    ZONE = ProviderApp::ScheduleTime::ZONE
    START_TIMES = (6..22).flat_map { |h| [ format("%02d:00", h), format("%02d:30", h) ] }.push("23:00").freeze
    LIST_DAYS = 90

    before_action :load_provider
    before_action :load_slot, except: :index
    before_action :require_not_deactivated, only: %i[time update_time coach update_coach]
    before_action :require_changeable, only: %i[time update_time coach update_coach cancel confirm_cancel]
    before_action :require_academy, only: %i[coach update_coach]

    helper_method :cairo, :slot_when, :return_to_param

    def index
      @recent = params[:range] == "recent"
      @coaches = @provider.kind == "academy" ? @provider.gym_users.coaching.order(Arel.sql("is_owner DESC"), :created_at).to_a : []
      @coach = @coaches.find { |c| c.id == params[:coach] }
      result = ProviderApp::SessionList.call(provider: @provider, scope: @provider.session_slots, days: LIST_DAYS,
                                             coach_id: @coach&.id)
      @sessions = result[:sessions].select { |s| s[:past] == @recent }
      @sessions = @sessions.reverse if @recent
    end

    # One session: its clients, what they said and the attendance marks (the admin can mark once it started).
    def show
      owner = @provider.gym_users.find_by(is_owner: true)
      slot = @provider.session_slots.includes(:branch, :coach, bookings: :client).find(@slot.id)
      @session = ProviderApp::SessionList.json(slot, owner)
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
      @form = { date: cairo(@slot.starts_at).strftime("%Y-%m-%d"), time: cairo(@slot.starts_at).strftime("%H:%M"), note: "" }
      load_busy
    end

    def update_time
      @form = form_params(:date, :time, :note)
      result = ProviderApp::SessionReschedule.call(provider: @provider, slot: @slot, moved_by: current_admin,
                                                   starts_at: starts_at_from(@form), note: @form[:note])
      redirect_to return_path, notice: "Session moved. #{clients_told(result[:notified])}"
    rescue ApiError => e
      @error = message_for(e, coach_name: current_coach&.name)
      load_busy
      render :time, status: :unprocessable_entity
    end

    def coach
      @form = { coach_id: "", note: "" }
      load_candidates
    end

    def update_coach
      @form = form_params(:coach_id, :note)
      result = ProviderApp::SessionCoachChange.call(provider: @provider, slot: @slot, changed_by: current_admin,
                                                    coach_id: @form[:coach_id], note: @form[:note])
      redirect_to return_path, notice: "Coach changed. #{clients_told(result[:notified])}"
    rescue ApiError => e
      load_candidates
      picked = @candidates.find { |c| c[:id] == @form[:coach_id] }
      @error = message_for(e, coach_name: picked && picked[:name])
      render :coach, status: :unprocessable_entity
    end

    def cancel
      @form = { reason: "" }
    end

    def confirm_cancel
      @form = form_params(:reason)
      result = ProviderApp::SessionCancellation.call(provider: @provider, slot: @slot, cancelled_by: current_admin,
                                                     reason: @form[:reason])
      redirect_to return_path, notice: "Session cancelled. #{clients_told(result[:notified])}"
    rescue ApiError => e
      @error = message_for(e)
      render :cancel, status: :unprocessable_entity
    end

    private

    def cairo(time) = time.in_time_zone(ZONE)

    # "Tue 15 Dec, 18:00" in Cairo time.
    def slot_when(time) = cairo(time).strftime("%a %-d %b, %H:%M")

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

    # Where to go after an action (and the hidden field the forms carry): the page it came from, if in /admin.
    def return_to_param = safe_admin_return_to(params[:return_to])

    def return_path = return_to_param || admin_provider_sessions_path(@provider)

    def mark_error(error)
      case error.message
      when "session not started" then "This session hasn't started yet, so attendance can't be marked."
      when "session cancelled" then "This session was cancelled."
      when "booking not booked" then "That booking is no longer booked."
      else "Couldn't save the attendance."
      end
    end

    def require_changeable
      return if @slot.status == "open" && @slot.starts_at > Time.current

      redirect_to admin_provider_sessions_path(@provider), alert: "That session has started or is no longer open, so it can't be changed."
    end

    def require_academy
      head :not_found unless @provider.kind == "academy"
    end

    def current_coach
      owner = @provider.gym_users.find_by(is_owner: true)
      @slot.coach || owner
    end

    def load_busy
      @coach_name = current_coach&.name
      @busy = ProviderApp::SessionReschedule.busy(slot: @slot)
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
      time = form[:time][0, 5]
      return "" unless form[:date].match?(/\A\d{4}-\d\d-\d\d\z/) && time.match?(/\A\d\d:\d\d\z/)

      ZONE.parse("#{form[:date]} #{time}")&.iso8601.to_s
    rescue ArgumentError
      ""
    end

    def clients_told(count)
      count.zero? ? "No clients were booked." : "#{count} #{'client'.pluralize(count)} notified."
    end

    def message_for(error, coach_name: nil)
      case error.message
      when "session already started" then "This session has already started."
      when "session not open" then "This session is no longer open."
      when "note too long" then "The note is too long (#{ProviderApp::SessionReschedule::MAX_NOTE} characters at most)."
      when "reason too long" then "The reason is too long (#{ProviderApp::SessionCancellation::MAX_REASON} characters at most)."
      when "invalid time" then "Pick a different time, from 1 hour to 30 days from now."
      when "invalid coach" then "Choose one of the listed coaches."
      when "coach busy"
        conflict = error.extra[:conflict]
        who = coach_name.presence || "The coach"
        conflict ? "#{who} is busy then: session at #{conflict[:branchName]}, #{slot_when(Time.iso8601(conflict[:startsAt]))}." : "#{who} is busy then."
      else error.message
      end
    end
  end
end
