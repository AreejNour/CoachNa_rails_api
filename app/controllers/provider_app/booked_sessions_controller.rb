module ProviderApp
  # Sessions with who booked them: the list, and one on its own. (`SessionsController` is the sign-in one.)
  class BookedSessionsController < BaseController
    def index
      input = SessionListInputValidator.call!(params)
      # An academy coach sees their own sessions, whoever they ask for.
      whose = academy_coach? ? { own_coach_id: current_gym_user.id } : { coach_id: input.coach_id }
      loaded = SessionListContext.load(provider_id: current_provider.id, window: input.window, **whose)
      render_success(SessionListDto.new(loaded).as_json)
    end

    # Past and cancelled sessions, in pages (SessionHistory).
    def history
      filters = { q: params[:q], coach_id: academy_coach? ? nil : params[:coachId], branch_id: params[:branchId], sport: SessionSport.parse(params[:sport]),
                  kind: params[:kind], status: params[:status], from: params[:from], to: params[:to], before: params[:before] }
      render_success(ProviderApp::SessionHistory.call(provider: current_provider, scope: own_rows(current_provider.session_slots), filters: filters))
    end

    # One session, however old or far ahead, for its own page.
    def show
      slot = own_rows(current_provider.session_slots)
             .includes(:branch, :coach, :rule, :sport, bookings: [ :client, :child, :replacement_requests, { switched_to: { slot: %i[branch coach] } } ])
             .find_by(id: params[:slot_id]) || raise(ApiError.new(404, "not found"))
      render_success({ session: ProviderApp::SessionDetail.call(provider: current_provider, slot: slot, viewer: current_gym_user) })
    end
  end
end
