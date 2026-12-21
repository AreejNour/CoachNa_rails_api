require "support/weekly_times"

# The place of WeeklyTimes, changed one weekly time at a time by an admin.
module AdminWeeklyTimes
  include WeeklyTimes

  # What the form sends: for a new group of Sara's on Sunday, or for `rule` as it is.
  def form(rule = nil, **changes)
    base = { branch_id: @main.id, coach_id: @sara.id, kind: "group", weekday: "0", start_time: "17:00", end_time: "18:00", capacity: "8", audience: "mixed", note: "", published: "1" }
    base.merge!(branch_id: rule.branch_id, coach_id: rule.coach_id.to_s, kind: rule.kind, weekday: rule.weekday.to_s, start_time: rule.start_time.strftime("%H:%M"),
                end_time: rule.end_time.strftime("%H:%M"), capacity: rule.capacity.to_s, audience: rule.audience, sport: rule.sport_key, note: rule.note.to_s,
                published: rule.published ? "1" : "0") if rule
    base.merge(changes)
  end

  def read_form(rule = nil, **) = Admin::WeeklyTimeInputValidator.call!(form(rule, **), academy: @provider.kind == "academy")

  def load_one(rule, input = nil)
    asked = input || rule
    context = Admin::WeeklyTimeContext.load(provider_id: @provider.id, coach_id: asked.coach_id, branch_id: asked.branch_id, time_id: rule&.id, offers_group: true, now: Time.current)
    ProviderApp::WeeklyTimesDto.new(context, provider: @provider, user: nil)
  end

  def change(action, rule = nil, **form)
    Admin::ChangeWeeklyTimeOrchestrator.call(provider: Provider.find(@provider.id), action: action, time: rule && AvailabilityRule.find(rule.id),
                                             input: (read_form(rule, **form) if %i[create update].include?(action)))
  end
end
