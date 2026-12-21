require "test_helper"
require "support/weekly_times"
require "support/crowd"

class Admin::WeeklyTimeContextTest < ActiveSupport::TestCase
  include WeeklyTimes

  setup do
    freeze_time
    make_place
  end

  def load_time(rule = nil, coach: rule ? rule.coach : @sara, branch: rule&.branch || @main, offers_group: true, coach_times: true)
    id = ->(value) { value.respond_to?(:id) ? value.id : value }
    Admin::WeeklyTimeContext.load(provider_id: @provider.id, coach_id: id.(coach), branch_id: id.(branch), time_id: rule&.id, offers_group: offers_group, coach_times: coach_times,
                                  now: Time.current)
  end

  def ids(rows) = rows.map(&:id).sort

  test "four queries, for one weekly time and for 60" do
    rule = weekly_with_sessions
    one = trips { load_time(rule) }.size
    60.times { |n| weekly_with_sessions(weekday: n % 7, at: format("%02d:00", 6 + (n / 7)), to: format("%02d:00", 7 + (n / 7))).then { |r| book(coming(r).first) } }
    assert_equal [ 4, 4 ], [ one, trips { load_time(rule) }.size ]
    assert_equal 3, trips { load_time(offers_group: false) }.size # a new private time has no sessions to read
  end

  test "rows come back as the models read them, people without their password" do
    rule = weekly(sport_id: sport_id("swimming"), note: "Bring a towel", member_seats: 2)
    slot = session(rule, rescheduled_at: 1.hour.ago, rule_starts_at: 2.days.from_now, reschedule_note: "x")
    loaded = load_time(rule)
    assert_equal AvailabilityRule.find(rule.id).attributes, loaded.times.sole.attributes
    assert_equal SessionSlot.find(slot.id).attributes, loaded.sessions.sole.attributes
    assert_equal Branch.find(@main.id).attributes, loaded.branches.sole.attributes
    assert_equal ids([ @owner, @sara ]), ids(loaded.members)
    assert_equal GymUser.find(@sara.id).attributes.except("password_hash"), loaded.members.find { _1.id == @sara.id }.attributes
  end

  test "its own sessions in any status, and those moved away from a coming date" do
    rule = weekly
    kept = [ session(rule), session(rule, at: 4.days.from_now, status: "cancelled"), session(rule, at: 5.days.from_now, closed_at: Time.current),
             session(rule, at: 2.hours.ago, rule_starts_at: 6.days.from_now, rescheduled_at: Time.current), session(rule, at: 7.days.from_now, coach: @omar) ]
    session(rule, at: 1.day.ago)
    session(weekly(weekday: 1), at: 9.days.from_now)
    assert_equal ids(kept), ids(load_time(rule, offers_group: false).sessions)
  end

  test "the coach's booked sessions, at every branch, only when a group is offered" do
    rule = weekly
    booked, paying = session(at: 4.days.from_now), session(at: 5.days.from_now, branch: @zayed)
    book(booked)
    book(paying, "pending_payment")
    book(session(at: 6.days.from_now), "cancelled")
    book(session(at: 7.days.from_now, coach: @omar))
    book(session(at: 8.days.from_now).tap { _1.update!(status: "cancelled") })
    assert_equal ids([ booked, paying ]), ids(load_time(rule).sessions)
    assert_empty load_time(rule, offers_group: false).sessions
    assert_equal ids([ booked, paying ]), ids(load_time.sessions)
  end

  test "each session comes once, with what its bookings say and its version" do
    rule = weekly
    slot = session(rule)
    book(slot)
    loaded = load_time(rule)
    assert_equal [ slot.id ], loaded.sessions.map(&:id)
    assert_equal [ true, true, true ], loaded.bookings.fetch(slot.id).then { [ _1.any, _1.booked, _1.held ] }
    assert_equal [ rule.id, slot.id ].sort, loaded.versions.keys.sort
    assert loaded.versions.values.all?(String)
  end

  test "a time given to another coach comes with its sessions, and that coach's times" do
    rule, theirs = weekly(coach: @omar), weekly(weekday: 1)
    slot = session(rule)
    loaded = load_time(rule, coach: @sara)
    assert_equal ids([ rule, theirs ]), ids(loaded.times)
    assert_equal [ slot.id ], loaded.sessions.map(&:id)
  end

  test "the weekly time of a booked session in the way comes too, whoever's it is" do
    rule = weekly(coach: @omar)
    book(session(rule, coach: @sara, coach_changed_at: Time.current))
    assert_equal [ rule.id ], load_time.times.map(&:id)
  end

  test "the owner is the same coach as no coach at all" do
    named, unnamed = weekly(coach: @owner), weekly(coach: nil, weekday: 1)
    weekly(coach: @sara, weekday: 2)
    book(one_off = session(coach: nil))
    [ @owner, nil ].each do |coach|
      loaded = load_time(coach: coach)
      assert_equal ids([ named, unnamed ]), ids(loaded.times)
      assert_equal [ one_off.id ], loaded.sessions.map(&:id)
    end
  end

  test "without the coach's other times: only the one being changed, and those of its sessions" do
    rule, other = weekly, weekly(weekday: 1)
    slot = session(rule)
    loaded = load_time(rule, offers_group: false, coach_times: false)
    assert_equal [ [ rule.id ], [ slot.id ] ], [ loaded.times.map(&:id), loaded.sessions.map(&:id) ]
    assert_includes load_time(rule, offers_group: false).times.map(&:id), other.id
  end

  test "the branches: the asked one and those of the coach's times" do
    weekly(branch: @zayed)
    assert_equal ids([ @main, @zayed ]), ids(load_time.branches)
    assert_equal ids([ @main ]), ids(load_time(coach: @omar).branches)
  end

  test "who works at the asked branch" do
    assert_equal ids([ @owner, @sara ]), load_time.assigned_ids.sort
    assert_empty load_time(branch: @zayed).assigned_ids
  end

  test "another place's branch, coach and time are nobody's, and so is an id that is no id" do
    theirs = weekly
    here = @provider
    mine_before = [ @main, @sara ]
    make_place
    assert_not_equal here, @provider
    loaded = Admin::WeeklyTimeContext.load(provider_id: @provider.id, coach_id: mine_before[1].id, branch_id: mine_before[0].id, time_id: theirs.id, offers_group: true, now: Time.current)
    assert_empty loaded.branches + loaded.times + loaded.sessions
    assert_equal [ @owner.id ], loaded.members.map(&:id)
    assert_empty load_time(coach: "abc", branch: "'; drop").branches
  end

  test "no table is read in full when the tables are large" do
    rule = weekly_with_sessions
    book(coming(rule).first)
    book(session(at: 4.days.from_now))
    Crowd.add(@client, @sub)
    # `sports` (11 rows) is read whole on purpose, to put the sport ids in position order.
    assert_empty full_scans { load_time(rule) } - %w[sports]
    assert_empty full_scans { load_time } - %w[sports]
  end
end
