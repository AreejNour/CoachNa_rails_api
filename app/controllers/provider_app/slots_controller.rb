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
      authorize!("schedule.manage", branch: branch)
      require_assigned!(attrs[:coach_id], attrs[:branch_id])
      slot = current_provider.session_slots.create!(attrs.merge(rule_id: nil, booked_count: 0, status: "open"))
      render_success({ slot: ProviderApp::SlotJson.call(slot) }, status: :created)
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

    def require_schedulable!
      return if Provider::SCHEDULABLE_STATUSES.include?(current_provider.status)

      raise ApiError.new(409, "schedule not editable in current state")
    end

    def owned!(id)
      current_provider.session_slots.find_by(id: id) || raise(ApiError.new(404, "not found"))
    end
  end
end
