module ProviderApp
  # The sports a private coach or academy teaches. Editable while incomplete or approved (no re-review).
  class SportsController < BaseController
    def update
      unless Provider::SPORTS_EDITABLE_STATUSES.include?(current_provider.status)
        raise ApiError.new(409, "sports not editable")
      end

      authorize!("branch.edit", branch: current_provider.branch)
      sports = Sports.parse(params[:sports], kind: current_provider.kind)
      switch_academy_mode(sports) if current_provider.kind == "academy"
      current_provider.update!(sports: sports)
      render_success({ provider: ProviderJson.call(current_provider.reload) })
    end

    private

    # One academy sport covers everyone, so coaches' own sports are cleared. Going back to per-coach
    # copies the old sport onto every current member so nobody is left without one.
    def switch_academy_mode(sports)
      members = current_provider.gym_users.current
      if sports.any?
        members.update_all(sports: [], updated_at: Time.current)
      elsif current_provider.sports.any?
        members.update_all(sports: current_provider.sports, updated_at: Time.current)
      end
    end
  end
end
