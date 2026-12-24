module ProviderApp
  # A4: GET /provider/sessions/needs-coach — an academy owner's booked sessions still to come with no coach yet, soonest first,
  # each as the session list shows it (SessionRowDto, `coach` null). Layers (CLAUDE.md, "Simple read"): context, DTO.
  class NeedsCoachController < BaseController
    def index
      raise ApiError.new(403, "forbidden") unless current_provider.kind == "academy" && current_gym_user.is_owner

      sessions = NeedsCoachContext.load(provider_id: current_provider.id)
      render_success({ sessions: sessions.map { SessionRowDto.call(_1, nil) } })
    end
  end
end
