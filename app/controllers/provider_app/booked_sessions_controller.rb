module ProviderApp
  # Sessions with who booked them: the list, and one on its own. (`SessionsController` is the sign-in one.)
  class BookedSessionsController < BaseController
    DEFAULT_DAYS = 14
    MAX_DAYS = 60

    def index
      days = params[:days].present? ? params[:days].to_i.clamp(1, MAX_DAYS) : DEFAULT_DAYS
      coach_id = academy_coach? ? nil : params[:coachId].presence

      render_success(ProviderApp::SessionList.call(provider: current_provider, scope: own_rows(current_provider.session_slots),
                                                   days: days, coach_id: coach_id))
    end

    # One session, however old or far ahead, for its own page.
    def show
      slot = own_rows(current_provider.session_slots)
             .includes(:branch, :coach, :rule, bookings: [ :client, :child, :replacement_requests, { switched_to: { slot: %i[branch coach] } } ])
             .find_by(id: params[:slot_id]) || raise(ApiError.new(404, "not found"))
      render_success({ session: ProviderApp::SessionDetail.call(provider: current_provider, slot: slot, viewer: current_gym_user) })
    end
  end
end
