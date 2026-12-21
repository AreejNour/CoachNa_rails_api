# One weekly time changed as the admin panel does it: its form filled in from the time as it is, with `changes` typed over it.
module AdminWeeklyTimeChange
  def admin_change(provider, action, rule, **changes)
    form = { branch_id: rule.branch_id, coach_id: rule.coach_id.to_s, kind: rule.kind, weekday: rule.weekday.to_s, start_time: rule.start_time.strftime("%H:%M"),
             end_time: rule.end_time.strftime("%H:%M"), capacity: rule.capacity.to_s, member_seats: rule.member_seats.to_s, audience: rule.audience, sport: rule.sport_key,
             note: rule.note.to_s, published: rule.published ? "1" : "0" }.merge(changes)
    input = Admin::WeeklyTimeInputValidator.call!(form.compact, academy: provider.kind == "academy") if %i[create update].include?(action)
    Admin::ChangeWeeklyTimeOrchestrator.call(provider: Provider.find(provider.id), action: action, time: AvailabilityRule.find(rule.id), input: input)
  end
end
