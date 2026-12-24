module ProviderApp
  # A4: PATCH /provider/schedule-by { scheduleBy } — an academy's owner chooses who the timetable belongs to: "coach" (each coach's
  # own times, as before), "branch" (times per branch, the owner picks a coach per booked session) or "academy" (one timetable at
  # every branch). An academy's other coaches can't (BaseController, 403).
  class ScheduleByController < BaseController
    # JSON wrapping would nest the body under "schedule_by"; the key is read from the top level.
    wrap_parameters false

    def update
      input = ScheduleByInputValidator.call!(params)
      SaveScheduleByOrchestrator.call(provider_id: current_provider.id, input: input)
      render_success({ provider: ProviderJson.call(current_provider.reload) })
    end
  end
end
