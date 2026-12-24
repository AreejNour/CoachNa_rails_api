require "test_helper"

class ProviderApp::ScheduleRebuildTest < ActiveSupport::TestCase
  ZONE = ProviderApp::ScheduleTime::ZONE

  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "approved")
    @branch   = Branch.create!(provider: @provider, name: "Branch", status: "active")
    travel_to Time.utc(2027, 1, 4, 10, 0)
  end

  teardown { travel_back }

  def rule(**attrs)
    AvailabilityRule.create!({ sport_id: sport_id("swimming"),
      provider: @provider, branch: @branch, kind: "private",
      weekday: 0, start_time: "18:00", end_time: "19:00", published: true
    }.merge(attrs))
  end

  def slot(r, starts_at, booked: 0)
    SessionSlot.create!(sport_id: sport_id("swimming"), provider: @provider, branch: @branch, rule: r, kind: "private",
                        starts_at: starts_at, ends_at: starts_at + 1.hour, capacity: 1,
                        booked_count: booked, status: "open")
  end

  test "moves open slots to Cairo time, keeps booked ones, skips unpublished rules" do
    r = rule
    old_open = slot(r, Time.utc(2027, 1, 10, 18, 0)) # old UTC wall-clock, 2h late
    booked   = slot(r, Time.utc(2027, 1, 17, 18, 0), booked: 1)
    off      = rule(published: false, weekday: 2)

    out = StringIO.new
    result = ProviderApp::ScheduleRebuild.call(io: out)

    assert_equal({ rules: 1, booked: 1 }, result)
    assert_not SessionSlot.exists?(old_open.id)
    assert_equal Time.utc(2027, 1, 17, 18, 0), booked.reload.starts_at
    assert_equal 1, booked.booked_count
    assert_equal 0, off.session_slots.count
    assert_equal 1, r.session_slots.where(starts_at: Time.utc(2027, 1, 10, 16, 0)).count
    assert r.session_slots.where(booked_count: 0).all? { |s| s.starts_at.in_time_zone(ZONE).strftime("%H:%M") == "18:00" }

    lines = out.string.lines.map(&:chomp)
    assert_equal "Rebuilt 1 rules. Booked sessions at the old time (kept, closed to new bookings): 1", lines.first
    assert_equal "#{booked.id} Test Trainer #{booked.starts_at.in_time_zone(ZONE).strftime('%a %d %b %H:%M')} private 1/1 booked — closed to new bookings", lines.second
  end

  test "clears leftover open unbooked sessions of unpublished rules, keeps their booked ones" do
    off     = rule(published: false)
    stale   = slot(off, Time.utc(2027, 1, 10, 18, 0))
    kept    = slot(off, Time.utc(2027, 1, 17, 18, 0), booked: 1)

    result = ProviderApp::ScheduleRebuild.call(io: StringIO.new)

    assert_equal 0, result[:rules]
    assert_not SessionSlot.exists?(stale.id)
    assert SessionSlot.exists?(kept.id)
    assert_equal 1, off.session_slots.count
  end

  test "partly booked group slot at the old time is closed to new bookings and listed" do
    r = rule(kind: "group", capacity: 10)
    g = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @provider, branch: @branch, rule: r, kind: "group",
                            starts_at: Time.utc(2027, 1, 10, 18, 0), ends_at: Time.utc(2027, 1, 10, 19, 0),
                            capacity: 10, booked_count: 3, status: "open")
    out = StringIO.new
    result = ProviderApp::ScheduleRebuild.call(io: out)

    assert_equal 1, result[:booked]
    assert_equal 3, g.reload.capacity
    assert_equal Time.utc(2027, 1, 10, 18, 0), g.starts_at
    assert_includes out.string, "#{g.id} Test Trainer Sun 10 Jan 20:00 group 3/10 booked — closed to new bookings"
  end

  test "booked slot already at the correct Cairo time is untouched and not listed" do
    r = rule(kind: "group", capacity: 10)
    ok = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @provider, branch: @branch, rule: r, kind: "group",
                             starts_at: Time.utc(2027, 1, 10, 16, 0), ends_at: Time.utc(2027, 1, 10, 17, 0),
                             capacity: 10, booked_count: 2, status: "open")
    out = StringIO.new
    result = ProviderApp::ScheduleRebuild.call(io: out)

    assert_equal 0, result[:booked]
    assert_equal 10, ok.reload.capacity
    assert_equal ["Rebuilt 1 rules. Booked sessions at the old time (kept, closed to new bookings): 0"], out.string.lines.map(&:chomp)
  end

  test "second run changes no data for a closed mis-timed slot" do
    r = rule(kind: "group", capacity: 10)
    g = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @provider, branch: @branch, rule: r, kind: "group",
                            starts_at: Time.utc(2027, 1, 10, 18, 0), ends_at: Time.utc(2027, 1, 10, 19, 0),
                            capacity: 10, booked_count: 3, status: "open")
    ProviderApp::ScheduleRebuild.call(io: StringIO.new)
    before = SessionSlot.order(:starts_at).pluck(:starts_at, :capacity, :booked_count)
    result = ProviderApp::ScheduleRebuild.call(io: StringIO.new)
    assert_equal before, SessionSlot.order(:starts_at).pluck(:starts_at, :capacity, :booked_count)
    assert_equal 1, result[:booked]
    assert_equal 3, g.reload.capacity
  end

  test "second run changes nothing" do
    r = rule
    slot(r, Time.utc(2027, 1, 10, 18, 0))
    ProviderApp::ScheduleRebuild.call(io: StringIO.new)
    before = SessionSlot.order(:starts_at).pluck(:starts_at)
    ProviderApp::ScheduleRebuild.call(io: StringIO.new)
    assert_equal before, SessionSlot.order(:starts_at).pluck(:starts_at)
  end
end
