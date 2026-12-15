module ProviderApp
  # A private coach's sport. Editable while incomplete or approved (no re-review). 409 "sport in use" (with
  # counts) when clients have booked or hold a package of a sport it would drop. An academy has no sport of its
  # own (its coaches have theirs): an empty list from an older app is accepted and changes nothing.
  class SportsController < BaseController
    def update
      unless Provider::SPORTS_EDITABLE_STATUSES.include?(current_provider.status)
        raise ApiError.new(409, "sports not editable")
      end

      authorize!("branch.edit", branch: current_provider.branch)
      sports = Sports.parse(params[:sports], kind: current_provider.kind)
      unless current_provider.kind == "academy"
        ProviderApp::SessionSport.changing!(current_provider) { current_provider.update!(sports: sports) }
      end
      render_success({ provider: ProviderJson.call(current_provider.reload) })
    end
  end
end
