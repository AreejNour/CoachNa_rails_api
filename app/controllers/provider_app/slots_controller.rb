module ProviderApp
  class SlotsController < BaseController
    def index
      from = (ProviderApp::ScheduleTime::ZONE.parse(params[:from].to_s) rescue nil)
      to   = (ProviderApp::ScheduleTime::ZONE.parse(params[:to].to_s) rescue nil)

      slots = own_rows(current_provider.session_slots).open.upcoming.order(:starts_at)
      slots = slots.where("starts_at >= ?", from) if from
      slots = slots.where("starts_at <= ?", to)   if to

      render_success({ slots: slots.map { ProviderApp::SlotJson.call(_1) } })
    end

    def create
      require_schedulable!
      attrs  = ProviderApp::SlotParams.parse(params, provider: current_provider)
      attrs[:audience] = ProviderApp::ProviderAudience.for_session(current_provider, attrs[:audience]) if attrs.key?(:audience)
      branch = current_provider.branches.find_by(id: attrs[:branch_id]) || raise(ApiError.new(404, "branch not found"))
      if academy_coach?
        # A coach adds sessions for themself only, at a branch they are assigned to.
        attrs[:coach_id] = current_gym_user.id
        unless ProviderApp::CoachBranches.assigned?(current_gym_user, branch.id, provider: current_provider)
          raise ApiError.new(403, "forbidden")
        end
      else
        authorize!("schedule.manage", branch: branch)
        # An explicit coach is checked by SessionCreate for every caller; only the owner (no coachId) is checked here.
        require_assigned!(attrs[:coach_id], attrs[:branch_id]) if attrs[:coach_id].blank?
      end
      client_id = params[:clientId].presence
      CoachApp::Input.invalid! if client_id && !client_id.is_a?(String)
      result = ProviderApp::SessionCreate.call(provider: current_provider, attrs: attrs, created_by: current_gym_user,
                                               client_id: client_id)
      render_success({ slot: ProviderApp::SlotJson.call(result[:slot]), notified: result[:notified],
                       bookedClientId: result[:booked_client_id] }, status: :created)
    end

    # How many clients a new session of this kind and audience would tell.
    def preview
      kind, audience = kind_and_audience
      render_success(ProviderApp::SessionAudienceClients.preview(provider: current_provider, kind: kind, audience: audience))
    end

    # Clients a private session can be booked for (an active private package with sessions left).
    def private_clients
      _, audience = kind_and_audience(kind: "private")
      list = ProviderApp::SessionAudienceClients.private_clients(provider: current_provider, audience: audience)
      render_success({ clients: list.map { { id: _1[:id], name: _1[:name], sessionsLeft: _1[:sessions_left] } } })
    end

    def destroy
      slot = owned!(params[:id])
      authorize!("schedule.manage", branch: slot.branch)
      require_schedulable!
      slot.with_lock do
        # Booked clients must be told: that is POST /provider/sessions/:slot_id/cancel.
        raise ApiError.new(409, "slot has booked clients; use cancel session to notify clients") if slot.bookings.active.exists?

        slot.update!(status: "cancelled")
      end
      render_success({})
    end

    private

    def kind_and_audience(kind: params[:kind])
      CoachApp::Input.invalid! unless ProviderApp::SlotParams::KINDS.include?(kind)
      audience = params[:audience].presence || "mixed"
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
