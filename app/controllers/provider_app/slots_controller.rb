module ProviderApp
  class SlotsController < BaseController
    def index
      from = (ProviderApp::ScheduleTime::ZONE.parse(params[:from].to_s) rescue nil)
      to   = (ProviderApp::ScheduleTime::ZONE.parse(params[:to].to_s) rescue nil)

      slots = own_rows(current_provider.session_slots).open.upcoming.standing.includes(:sport, *(:rule if OpenTimes.ready?)).order(:starts_at) # C: openTime
      slots = slots.where("starts_at >= ?", from) if from
      slots = slots.where("starts_at <= ?", to)   if to

      render_success({ slots: slots.map { ProviderApp::SlotJson.call(_1) } })
    end

    def create
      require_schedulable!
      attrs  = ProviderApp::SlotParams.parse(params, provider: current_provider)
      attrs[:audience] = ProviderApp::ProviderAudience.for_session(current_provider, attrs[:audience]) if attrs.key?(:audience)
      attrs[:whole_place] = false if attrs[:whole_place] && attrs[:audience] != "women" # D1: a place for one type only
      branch = current_provider.branches.find_by(id: attrs[:branch_id]) || raise(ApiError.new(404, "branch not found"))
      BranchHiding.require_open!(current_provider, branch)
      if academy_coach?
        # A coach adds sessions for themself only, at a branch they are assigned to.
        attrs[:coach_id] = current_gym_user.id
        unless ProviderApp::CoachBranches.assigned?(current_gym_user, branch.id, provider: current_provider)
          raise ApiError.new(403, "forbidden")
        end
      else
        authorize!("schedule.manage", branch: branch)
        # Branch assignment (a blank coach is the owner) is checked by SessionCreate for every caller.
      end
      client_id = params[:clientId].presence
      CoachApp::Input.invalid! if client_id && !client_id.is_a?(String)
      result = ProviderApp::SessionCreate.call(provider: current_provider, attrs: attrs, created_by: current_gym_user,
                                               client_id: client_id)
      render_success({ slot: ProviderApp::SlotJson.call(result[:slot]), notified: result[:notified],
                       bookedClientId: result[:booked_client_id] }, status: :created)
    end

    # How many clients a new session of this kind and audience would tell. `startsAt` (optional, here and below):
    # when it starts, so that packages ending before it are left out.
    def preview
      kind, audience = kind_and_audience
      # Nobody is told about the sessions of a coach CoachNa hasn't approved (SessionCreate).
      return render_success({ total: 0, package: 0, single: 0, hidden: true }) if coach_waits?

      render_success(ProviderApp::SessionAudienceClients.preview(provider: current_provider, kind: kind, audience: audience, now: covering, sport: asked_sport))
    end

    # Clients a private session can be booked for (an active private package with sessions left).
    def private_clients
      _, audience = kind_and_audience(kind: "private")
      return render_success({ clients: [] }) if coach_waits?

      list = ProviderApp::SessionAudienceClients.private_clients(provider: current_provider, audience: audience, now: covering, sport: asked_sport)
      render_success({ clients: list.map { { id: _1[:id], name: _1[:name], sessionsLeft: _1[:sessions_left] } } })
    end

    def destroy
      slot = owned!(params[:id])
      authorize!("schedule.manage", branch: slot.branch)
      require_schedulable!
      slot.with_lock do
        # Booked clients must be told: that is POST /provider/sessions/:slot_id/cancel.
        # So must a client who is paying for it right now (a gym's rule stays: booked ones only).
        taken = current_provider.kind == "gym" ? slot.bookings.active : ProviderApp::MoveClients.bookings(slot)
        raise ApiError.new(409, "slot has booked clients; use cancel session to notify clients") if taken.exists?

        slot.update!(status: "cancelled")
      end
      render_success({})
    end

    private

    # The sport id the session will get: the one chosen, or the only one its coach can give. Nil when neither is known.
    def asked_sport
      return @asked_sport if defined?(@asked_sport)

      @asked_sport = find_asked_sport
    end

    def find_asked_sport
      sport = ProviderApp::SessionSport.parse(params[:sport])
      return sport if sport || !(academy_coach? || params.key?(:coachId) || current_provider.kind == "trainer")

      taught = ProviderApp::SessionSport.choices(current_provider, academy_coach? ? current_gym_user.id : params[:coachId].presence)
      taught.first if taught.one?
    end

    # An academy's coach looking at their own sessions before CoachNa approved them. The owner's app knows it by itself.
    def coach_waits? = academy_coach? && !ProviderApp::SportDocumentService.takes_clients?(current_provider, current_gym_user.id, asked_sport)

    def covering
      [ Time.current, (ProviderApp::ScheduleTime::ZONE.parse(params[:startsAt].to_s) rescue nil) ].compact.max
    end

    def kind_and_audience(kind: params[:kind])
      CoachApp::Input.invalid! unless ProviderApp::SlotParams::KINDS.include?(kind)
      audience = params[:audience].presence || ProviderApp::ProviderAudience.default_for(current_provider)
      CoachApp::Input.invalid! unless SessionSlot::AUDIENCES.include?(audience)
      [ kind, ProviderApp::ProviderAudience.for_session(current_provider, audience) ]
    end

    def require_schedulable!
      return if Provider::SCHEDULABLE_STATUSES.include?(current_provider.status)

      raise ApiError.new(409, "schedule not editable in current state")
    end

    def owned!(id)
      current_provider.session_slots.find_by(id: id) || raise(ApiError.new(404, "not found"))
    end
  end
end
