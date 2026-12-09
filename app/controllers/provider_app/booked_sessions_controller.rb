module ProviderApp
  # Upcoming sessions with who booked them. (`SessionsController` is the sign-in one.)
  class BookedSessionsController < BaseController
    DEFAULT_DAYS = 14
    MAX_DAYS = 60

    def index
      days = params[:days].present? ? params[:days].to_i.clamp(1, MAX_DAYS) : DEFAULT_DAYS
      coach_id = academy_coach? ? nil : params[:coachId].presence

      render_success(ProviderApp::SessionList.call(provider: current_provider, scope: own_rows(current_provider.session_slots),
                                                   days: days, coach_id: coach_id))
    end
  end
end
