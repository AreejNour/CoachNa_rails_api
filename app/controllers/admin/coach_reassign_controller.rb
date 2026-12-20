module Admin
  # Before an academy coach is removed, an admin gives each of their booked upcoming sessions to another coach
  # or cancels it, with no new time (the one place where a booked session can be cancelled). The rows are the same query the removal guard uses. Every rule and client notification lives
  # in ProviderApp::GiveSessionOrchestrator / CancelSessionOrchestrator (reached through the Sessions forms, with return_to).
  class CoachReassignController < BaseController
    ZONE = ProviderApp::ScheduleTime::ZONE
    DONE_WINDOW = 12.hours

    before_action :load_provider
    before_action :load_coach

    helper_method :slot_when, :reassign_path

    def show
      @rows = left_slots.includes(:branch, :coach, bookings: :client).order(:starts_at, :id).to_a
      @done = done_slots.includes(:branch, :coach, bookings: :client).order(:starts_at, :id).to_a
      @total = @rows.size + @done.size
      @targets = targets
      @owner_name = @provider.gym_users.find_by(is_owner: true)&.name
    end

    def give_all
      target = targets.find { _1.id == params[:to_coach_id].to_s }
      return redirect_to(reassign_path, alert: "Choose a coach to give the sessions to.") unless target

      moved = 0
      failed = []
      left_slots.includes(:branch).order(:starts_at, :id).each do |slot|
        input = ProviderApp::GiveSessionInputValidator.call!(session_id: slot.id, coach_id: target.id)
        ProviderApp::GiveSessionOrchestrator.call(provider: @provider, by: current_admin, input: input, starts_at: slot.starts_at)
        moved += 1
      rescue ApiError => e
        failed << "#{slot_when(slot.starts_at)} (#{reason_for(e, target)})"
      end
      message = "#{moved} moved to #{target.name}"
      message += "; #{failed.size} couldn't: #{failed.join(', ')}" if failed.any?
      redirect_to reassign_path, failed.any? ? { alert: "#{message}." } : { notice: "#{message}." }
    end

    private

    def slot_when(time) = time.in_time_zone(ZONE).strftime("%a %-d %b, %H:%M")

    def reassign_path = admin_provider_coach_reassign_path(@provider, @coach.id)

    def load_provider
      @provider = Provider.find(params[:provider_id])
      Admin::ProviderEditing.check!(@provider)
      redirect_to admin_provider_path(@provider), alert: "Only academies have coaches." unless @provider.kind == "academy"
    rescue Admin::ProviderEditing::Error => e
      redirect_to admin_provider_path(@provider), alert: e.message
    end

    def load_coach
      @coach = @provider.gym_users.current.find_by(id: params[:coach_id])
      redirect_to admin_provider_path(@provider), alert: "Coach not found." unless @coach
      redirect_to admin_provider_path(@provider), alert: "The owner can't be removed." if @coach&.is_owner
    end

    def left_slots = ProviderApp::AcademyCoaches.booked_upcoming_slots(@provider, @coach)

    # What the admin already dealt with from this page: sessions the coach no longer holds (given away or
    # cancelled by an admin just now), so the page can show "Now with ..." / "Cancelled".
    def done_slots
      since = DONE_WINDOW.ago
      changed = @provider.session_slots.where(coach_changed_by_admin: true, coach_changed_from_name: @coach.name)
                         .where.not(coach_id: @coach.id)
                         .where("coach_changed_at > ?", since).where("starts_at > ?", Time.current)
      cancelled = @provider.session_slots.where(coach_id: @coach.id, status: "cancelled", cancelled_by_admin: true)
                           .where("cancelled_at > ?", since).where("starts_at > ?", Time.current)
      @provider.session_slots.where(id: changed.select(:id)).or(@provider.session_slots.where(id: cancelled.select(:id)))
               .ever_booked
    end

    def targets
      @provider.gym_users.coaching.where.not(id: @coach.id).order(:name).to_a
    end

    def reason_for(error, target)
      case error.message
      when "coach busy" then "#{target.name} is busy then"
      when "invalid coach" then "#{target.name} isn't approved for that sport, or doesn't teach it"
      when "session already started" then "already started"
      when "session not open" then "no longer open"
      else error.message
      end
    end
  end
end
