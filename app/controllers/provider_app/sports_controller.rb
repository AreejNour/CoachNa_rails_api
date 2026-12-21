module ProviderApp
  # A private coach's one sport, or an academy's list (what clients browse it by). Editable while incomplete or approved
  # (no re-review). 409 "sport in use" (with counts) when clients have booked or hold a package of a sport it would drop;
  # for an academy, 409 "sport taught" (with the coaches' names) when a coach teaches a sport it would drop.
  class SportsController < BaseController
    def update
      unless Provider::SPORTS_EDITABLE_STATUSES.include?(current_provider.status)
        raise ApiError.new(409, "sports not editable")
      end

      authorize!("branch.edit", branch: current_provider.branch)
      sport_ids = Sports.parse(params[:sports], kind: current_provider.kind)
      SessionSport.save_list!(current_provider, sport_ids)
      render_success({ provider: ProviderJson.call(current_provider.reload) })
    end
  end
end
