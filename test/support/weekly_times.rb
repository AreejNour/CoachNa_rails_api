require "support/trips"

# An academy with an owner who coaches, Sara and Omar, two branches, and ways to add weekly times, sessions and bookings.
module WeeklyTimes
  include Trips

  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze
  ZONE = ProviderApp::ScheduleTime::ZONE

  def make_place(kind: "academy", **attrs)
    @provider = Provider.create!(name: "Place", kind: kind, status: "approved", **attrs)
    @provider.sport_ids = [ sport_id("swimming") ] unless kind == "gym"
    @main, @zayed = %w[Main Zayed].map { Branch.create!(provider: @provider, name: _1, status: "active", session_minutes: 60) }
    @owner = member("Owner", is_owner: true, coaches: true)
    @sara = member("Sara", coaches: true)
    @omar = member("Omar", coaches: true)
    [ @owner, @sara, @omar ].each { _1.sport_ids = [ sport_id("swimming") ] } if kind == "academy"
    [ @owner, @sara ].each { CoachBranch.find_or_create_by!(gym_user_id: _1.id, branch_id: @main.id) }
    @client = Client.create!(phone: phone, password_hash: HASH, full_name: "Nour")
    @sub = Subscription.create!(client: @client, coach: nil, partner_type: "training", provider_id: @provider.id, status: "active", price_piastres: 1,
                                commission_percent: 0, commission_piastres: 0, starts_at: 1.day.ago, ends_at: 90.days.from_now)
  end

  def phone = format("+2010%08d", @phone = (@phone || rand(90_000_000)) + 1)
  def member(name, **attrs) = GymUser.create!(provider: @provider, name: name, phone: phone, password_hash: HASH, status: "active", **attrs)

  def weekly(coach: @sara, branch: @main, kind: "group", weekday: 0, at: "17:00", to: "18:00", **attrs)
    base = { provider: @provider, branch: branch, coach: coach, kind: kind, weekday: weekday, start_time: at, end_time: to, capacity: (8 if kind == "group"), published: true,
             audience: "mixed", sport_id: (sport_id("swimming") unless @provider.kind == "gym") }
    AvailabilityRule.create!(base.merge(attrs))
  end

  # A weekly time with its sessions, as saving it makes them.
  def weekly_with_sessions(**attrs) = weekly(**attrs).tap { ProviderApp::SlotGenerator.materialize_rule(_1) }

  def session(rule = nil, at: 3.days.from_now, **attrs)
    base = { provider: @provider, branch: rule&.branch || @main, coach: rule ? rule.coach : @sara, rule: rule, kind: rule&.kind || "private", starts_at: at, ends_at: at + 1.hour,
             capacity: 8, booked_count: 0, status: "open", audience: "mixed", sport_id: rule&.sport_id || sport_id("swimming") }
    SessionSlot.create!(base.merge(attrs))
  end

  # As the Node API does: a booked or paying client also takes a seat.
  def book(slot, status = "booked")
    SessionSlot.where(id: slot.id).update_all("booked_count = booked_count + 1") unless status == "cancelled"
    Booking.create!(client: @client, slot: slot, subscription_id: @sub.id, provider_id: @provider.id, status: status)
  end

  def coming(rule) = SessionSlot.where(rule_id: rule.id).upcoming.order(:starts_at).to_a

  def load_context(coach: @sara, branch: @main, times: [], user: @owner, now: Time.current)
    id = ->(value) { value.respond_to?(:id) ? value.id : value }
    ProviderApp::WeeklyTimesContext.load(provider_id: @provider.id, user_id: user&.id, coach_id: id.(coach), branch_id: id.(branch), time_ids: times.map(&id), now: now,
                                          academy: @provider.kind == "academy", no_coach: @provider.kind == "academy" && @provider.schedule_by != "coach")
  end

  def load_week(user: @owner, **) = ProviderApp::WeeklyTimesDto.new(load_context(user: user, **), provider: @provider, user: user)

  # ---- What the app sends

  def ask_week(days = {}, coach: @sara, branch: @main, minutes: 60, audience: "mixed", busy: [], **range)
    { branchId: branch.id, coachId: coach&.id, sessionMinutes: minutes, audience: audience, busy: busy,
      days: days.map { |weekday, (from, to)| { weekday: weekday, ranges: [ { start: from, end: to, **range } ] } } }
  end

  def ask_group(weekdays = [ 0 ], at: "17:00", to: "18:00", of: [], coach: @sara, branch: @main, **attrs)
    { ruleIds: of.map(&:id), branchId: branch.id, coachId: coach&.id, weekdays: weekdays, startTime: at, endTime: to, audience: "mixed", seats: 8, memberSeats: 0 }.merge(attrs)
  end

  def params(week: nil, groups: []) = ActionController::Parameters.new(week: week, groups: groups).permit!
  def read_input(**) = ProviderApp::WeeklyTimesInputValidator.call!(params(**))

  def save(user: @owner, **)
    ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: Provider.find(@provider.id), user: user, input: read_input(**))
  end

  def assert_refused(status, message, &)
    error = assert_raises(ApiError, &)
    assert_equal [ status, message ], [ error.status, error.message ]
  end
end
