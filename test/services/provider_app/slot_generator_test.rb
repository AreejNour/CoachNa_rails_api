require "test_helper"

class ProviderApp::SlotGeneratorTest < ActiveSupport::TestCase
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "approved")
    @branch   = Branch.create!(provider: @provider, name: "Branch", status: "active")
  end

  def rule(**attrs)
    AvailabilityRule.create!({ sport_id: sport_id("swimming"),
      provider: @provider, branch: @branch, kind: "private",
      weekday: 1, start_time: "09:00", end_time: "10:00", published: true
    }.merge(attrs))
  end

  test "weekly 18:00 rule is Cairo wall-clock: 16:00Z in winter, 15:00Z in summer" do
    r = rule(weekday: 0, start_time: "18:00", end_time: "19:00") # Sunday
    travel_to Time.utc(2027, 1, 4, 10, 0) do
      ProviderApp::SlotGenerator.materialize_rule(r, weeks_ahead: 1)
    end
    assert_equal Time.utc(2027, 1, 10, 16, 0), r.session_slots.order(:starts_at).first.starts_at
    assert_equal Time.utc(2027, 1, 10, 17, 0), r.session_slots.order(:starts_at).first.ends_at

    r2 = rule(weekday: 0, start_time: "18:00", end_time: "19:00")
    travel_to Time.utc(2027, 7, 5, 10, 0) do
      ProviderApp::SlotGenerator.materialize_rule(r2, weeks_ahead: 1)
    end
    assert_equal Time.utc(2027, 7, 11, 15, 0), r2.session_slots.order(:starts_at).first.starts_at
  end

  test "near midnight UTC uses Cairo's date and skips passed occurrences" do
    # 2027-01-10 23:30 UTC is already Monday 2027-01-11 01:30 in Cairo.
    r = rule(weekday: 1, start_time: "01:00", end_time: "02:00") # Monday 01:00 Cairo = 23:00Z Sunday, already passed
    travel_to Time.utc(2027, 1, 10, 23, 30) do
      ProviderApp::SlotGenerator.materialize_rule(r, weeks_ahead: 1)
    end
    starts = r.session_slots.order(:starts_at).pluck(:starts_at)
    assert_equal Time.utc(2027, 1, 17, 23, 0), starts.first
    assert_equal 1, starts.size

    r2 = rule(weekday: 1, start_time: "03:00", end_time: "04:00") # Monday 03:00 Cairo, still ahead today
    travel_to Time.utc(2027, 1, 10, 23, 30) do
      ProviderApp::SlotGenerator.materialize_rule(r2, weeks_ahead: 1)
    end
    assert_equal Time.utc(2027, 1, 11, 1, 0), r2.session_slots.order(:starts_at).first.starts_at
  end

  test "session length survives the spring-forward night" do
    r = rule(weekday: 5, start_time: "00:30", end_time: "01:15") # Friday
    travel_to Time.utc(2027, 4, 28, 10, 0) do
      ProviderApp::SlotGenerator.materialize_rule(r, weeks_ahead: 2)
    end
    spring = r.session_slots.find_by!(starts_at: ProviderApp::ScheduleTime::ZONE.local(2027, 4, 30, 1, 30))
    assert_equal 45.minutes, spring.ends_at - spring.starts_at
    normal = r.session_slots.where.not(id: spring.id).first
    assert_equal 45.minutes, normal.ends_at - normal.starts_at
  end

  test "unpublished rule generates no slots" do
    r = rule(published: false)
    ProviderApp::SlotGenerator.materialize_rule(r)
    assert_equal 0, r.session_slots.count
  end

  test "published weekly rule generates one slot per matching weekday with capacity 1 and open status" do
    r = rule(weekday: 1) # Monday
    ProviderApp::SlotGenerator.materialize_rule(r)

    slots = r.session_slots.reload
    assert slots.count >= 7 # ~8 Mondays in 8 weeks
    slots.each do |s|
      assert_equal 1, s.capacity
      assert_equal "open", s.status
      assert_equal 1, s.starts_at.wday
    end
  end

  test "generated slots copy the rule's audience" do
    r = rule(audience: "kids")
    ProviderApp::SlotGenerator.materialize_rule(r)
    assert r.session_slots.count.positive?
    assert r.session_slots.all? { |s| s.audience == "kids" }
  end

  test "regeneration after an audience change keeps booked slots on the old audience" do
    r = rule(audience: "women")
    booked = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @provider, branch: @branch, rule: r, kind: "private", audience: "women",
                                 starts_at: 4.days.from_now, ends_at: 4.days.from_now + 1.hour, capacity: 1, booked_count: 1, status: "open")
    ProviderApp::SlotGenerator.materialize_rule(r)

    ProviderApp::SlotGenerator.purge_future_open(r)
    r.update!(audience: "men")
    ProviderApp::SlotGenerator.materialize_rule(r)

    assert_equal "women", booked.reload.audience
    others = r.session_slots.where.not(id: booked.id)
    assert others.count.positive?
    assert others.all? { |s| s.audience == "men" }
  end

  test "group rule uses the rule capacity" do
    r = rule(kind: "group", capacity: 12)
    ProviderApp::SlotGenerator.materialize_rule(r)
    assert r.session_slots.count.positive?
    assert r.session_slots.all? { |s| s.capacity == 12 }
  end

  test "materialize_rule is idempotent" do
    r = rule
    ProviderApp::SlotGenerator.materialize_rule(r)
    first = r.session_slots.count
    ProviderApp::SlotGenerator.materialize_rule(r)
    assert_equal first, r.session_slots.reload.count
  end

  test "purge_future_open deletes future open unbooked slots but keeps booked, cancelled and past" do
    r = rule
    future_open   = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @provider, branch: @branch, rule: r, kind: "private", starts_at: 3.days.from_now, ends_at: 3.days.from_now + 1.hour, capacity: 1, booked_count: 0, status: "open")
    future_booked = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @provider, branch: @branch, rule: r, kind: "private", starts_at: 4.days.from_now, ends_at: 4.days.from_now + 1.hour, capacity: 1, booked_count: 1, status: "open")
    cancelled     = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @provider, branch: @branch, rule: r, kind: "private", starts_at: 5.days.from_now, ends_at: 5.days.from_now + 1.hour, capacity: 1, booked_count: 0, status: "cancelled")
    past_open     = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @provider, branch: @branch, rule: r, kind: "private", starts_at: 3.days.ago, ends_at: 3.days.ago + 1.hour, capacity: 1, booked_count: 0, status: "open")

    ProviderApp::SlotGenerator.purge_future_open(r)

    assert_not SessionSlot.exists?(future_open.id)
    assert SessionSlot.exists?(future_booked.id)
    assert SessionSlot.exists?(cancelled.id)
    assert SessionSlot.exists?(past_open.id)
  end

  # Clients paying for a whole schedule hold several slots, locked in id order (coaches_api seat-hold.ts).
  # Anything here that changes several slots must lock them in the same order first, or the two can deadlock.
  def slot_statements
    seen = []
    callback = ->(*, payload) { seen << payload[:sql] if payload[:sql].match?(/session_slots/) && payload[:sql].match?(/FOR UPDATE|\A\s*(UPDATE|DELETE)/) }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
    seen
  end

  def assert_locks_in_id_order_first(statements)
    assert statements.any?, "expected slot changes"
    # SlotGenerator's own lock, or WeeklyTimesWriter's (changing the place's types, since 2026-12-22): ids in order either way.
    assert_match(/ORDER BY ("session_slots"\.)?"?id"?( ASC)? FOR UPDATE/, statements.first)
  end

  test "every change of several slots locks them in id order first" do
    provider = Provider.create!(name: "Lock Order", kind: "academy", status: "approved")
    branch = Branch.create!(provider: provider, name: "Main", status: "active")
    coach = GymUser.create!(provider: provider, name: "Omar", phone: "+201012370399", status: "active")
    rules = [ 1, 3 ].map do |weekday|
      AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: provider, branch: branch, coach: coach, kind: "private", weekday: weekday,
                               start_time: "09:00", end_time: "10:00", published: true, audience: "mixed")
    end
    rules.each { ProviderApp::SlotGenerator.materialize_rule(_1) }

    assert_locks_in_id_order_first(slot_statements { ProviderApp::SlotGenerator.purge_future_open(rules.first) })
    assert_locks_in_id_order_first(slot_statements { ProviderApp::ProviderAudience.set!(provider, "women") })
    # Removing a coach locks only the academy's row, first (step 9, approved 2026-12-22); its sessions change by row version.
    locks = []
    note = ->(*, payload) { locks << payload[:sql] if payload[:sql].include?("FOR ") }
    ActiveSupport::Notifications.subscribed(note, "sql.active_record") { ProviderApp::AcademyCoaches.remove!(provider, coach) }
    assert_equal [ "SELECT id FROM providers WHERE id = '#{provider.id}' FOR NO KEY UPDATE" ], locks
  end
end
