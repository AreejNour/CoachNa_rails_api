module ProviderApp
  # Sessions with who booked them: the list, and one on its own. (`SessionsController` is the sign-in one.)
  class BookedSessionsController < BaseController
    DEFAULT_DAYS = 14
    MAX_DAYS = 60
    # A month's page of a calendar: six weeks, and a day for the clock change.
    MAX_RANGE = 43.days

    def index
      days = params[:days].present? ? params[:days].to_i.clamp(1, MAX_DAYS) : DEFAULT_DAYS
      coach_id = academy_coach? ? nil : params[:coachId].presence

      render_success(ProviderApp::SessionList.call(provider: current_provider, scope: own_rows(current_provider.session_slots),
                                                   days: days, coach_id: coach_id, range: asked_range))
    end

    # Past and cancelled sessions, in pages (SessionHistory).
    def history
      filters = { q: params[:q], coach_id: academy_coach? ? nil : params[:coachId], branch_id: params[:branchId], sport: params[:sport],
                  kind: params[:kind], status: params[:status], from: params[:from], to: params[:to], before: params[:before] }
      render_success(ProviderApp::SessionHistory.call(provider: current_provider, scope: own_rows(current_provider.session_slots), filters: filters))
    end

    # One session, however old or far ahead, for its own page.
    def show
      slot = own_rows(current_provider.session_slots)
             .includes(:branch, :coach, :rule, bookings: [ :client, :child, :replacement_requests, { switched_to: { slot: %i[branch coach] } } ])
             .find_by(id: params[:slot_id]) || raise(ApiError.new(404, "not found"))
      render_success({ session: ProviderApp::SessionDetail.call(provider: current_provider, slot: slot, viewer: current_gym_user) })
    end

    private

    # `from` and `to` (ISO, `to` left out), or nil when neither was asked for.
    def asked_range
      return if params[:from].blank? && params[:to].blank?

      from, to = [ params[:from], params[:to] ].map { Time.iso8601(_1.to_s) }
      CoachApp::Input.invalid! unless from < to && to - from <= MAX_RANGE
      from...to
    rescue ArgumentError
      CoachApp::Input.invalid!
    end
  end
end
