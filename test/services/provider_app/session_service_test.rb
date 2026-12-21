require "test_helper"
require "support/weekly_times"

# Sessions follow what happened to their weekly times. Each test gives one step, as WeeklyTimeService notes it.
class ProviderApp::SessionServiceTest < ActiveSupport::TestCase
  include WeeklyTimes

  setup do
    travel_to ZONE.local(2026, 12, 1, 12, 0) # a Tuesday
    make_place
    @rule = weekly_with_sessions # Sundays 17:00
    @slots = coming(@rule)
  end

  # `edit`: what the weekly time became.
  def follow(what, edit: nil, **facts)
    week = load_week
    facts = { time: time_of(week, @rule).with(**edit.to_h), **facts } unless facts.key?(:groups) || facts.key?(:times)
    assert_no_trips { ProviderApp::SessionService.new(week).follow([ [ what, facts ] ]) }
  end

  def time_of(week, rule) = week.times.find { _1.id == rule.id }
  def ids(sessions) = sessions.map(&:id).sort

  test "a new time gets a session on each of its dates in the next 8 weeks" do
    SessionSlot.where(rule_id: @rule.id).delete_all
    plan = follow(:added)
    assert_equal 8, plan.added.size
    assert_equal @slots.map(&:starts_at), plan.added.map(&:starts_at)
    assert_equal [ @rule.id, "open", 8, 0, "mixed", @sara.id ], plan.added.first.then { [ _1.rule_id, _1.status, _1.capacity, _1.booked_count, _1.audience, _1.coach_id ] }
  end

  test "today counts only while its hour is still to come" do
    tuesday = ->(from) { follow(:added, edit: { id: SecureRandom.uuid, weekday: 2, from: from, to: from + 60 }).added.size }
    assert_equal [ 8, 9 ], [ tuesday.(11 * 60), tuesday.(12 * 60) ]
  end

  test "Cairo's clock change keeps the hour on the wall" do
    travel_to ZONE.local(2027, 4, 20, 12, 0)
    local = follow(:added, edit: { id: SecureRandom.uuid }).added.map { _1.starts_at.in_time_zone(ZONE).strftime("%H:%M") }
    assert_equal [ "17:00" ], local.uniq
    assert_equal 1, follow(:added, edit: { id: SecureRandom.uuid }).added.map { (_1.ends_at - _1.starts_at) / 3600 }.uniq.sole
  end

  test "a date that is cancelled, or moved away, is not made again" do
    @slots[0].update!(status: "cancelled")
    @slots[1].update!(rule_starts_at: @slots[1].starts_at, starts_at: @slots[1].starts_at + 2.hours, rescheduled_at: Time.current)
    assert_empty follow(:added).added
  end

  test "an unpublished time gets no sessions" do
    SessionSlot.where(rule_id: @rule.id).delete_all
    assert_empty follow(:added, edit: { published: false }).added
  end

  test "another hour: empty sessions are made again, booked ones stay where the client is, and are told" do
    book(@slots[0])
    plan = follow(:group_changed, edit: { from: 1140, to: 1200 }, other_hour: true)
    assert_equal ids(@slots.drop(1)), ids(plan.deleted)
    assert_equal 8, plan.added.size
    assert_equal [ [ @slots[0].id, Time.current ] ], plan.changed.map { [ _1.id, _1.closed_at ] }
    assert_equal 1, plan.kept_booked
  end

  test "the same hour: rows are changed in place, not deleted and added" do
    plan = follow(:group_changed, edit: { capacity: 12 }, other_hour: false)
    assert_equal [ [], [], [ 12 ], 8 ], [ plan.added, plan.deleted, plan.changed.map(&:capacity).uniq, plan.changed.size ]
    unchanged = follow(:group_changed, other_hour: false)
    assert_equal [ [], [], [] ], [ unchanged.added, unchanged.deleted, unchanged.changed ]
  end

  test "new seats reach booked sessions, never fewer than are booked" do
    @slots[0].update!(booked_count: 5)
    @slots[1].update!(booked_count: 1)
    plan = follow(:group_changed, edit: { capacity: 3 }, other_hour: false)
    assert_equal({ @slots[0].id => 5, @slots[1].id => 3 }, plan.changed.select { _1.booked_count.positive? }.to_h { [ _1.id, _1.capacity ] })
  end

  test "a session somebody once booked isn't deleted: it is cancelled and gives its date to a new one" do
    book(@slots[0], "cancelled")
    plan = follow(:given_other_type, edit: { audience: "women" })
    old = plan.changed.find { _1.id == @slots[0].id }
    assert_equal [ "cancelled", Time.current, nil ], [ old.status, old.cancelled_at, old.rule_id ]
    assert_equal [ @slots[0].starts_at ], plan.added.map(&:starts_at)
  end

  test "moved and handed-over sessions stay through a change, and go when the time stops" do
    @slots[0].update!(rescheduled_at: Time.current)
    @slots[1].update!(coach_changed_at: Time.current, coach: @omar)
    assert_empty ids(follow(:given_other_type, edit: { audience: "women" }).changed) & ids(@slots.first(2))
    assert_equal ids(@slots), ids(follow(:stopped, edit: { published: false }).deleted)
  end

  test "a closed session that belongs to the time again takes bookings again, if its type is offered" do
    @slots.first(2).each { _1.update!(booked_count: 1, closed_at: 1.day.ago) }
    @slots[1].update!(audience: "kids")
    @provider.update!(audiences: %w[mixed women])
    plan = follow(:group_changed, other_hour: false)
    assert_equal [ [ @slots[0].id, nil ] ], plan.changed.map { [ _1.id, _1.closed_at ] }
  end

  test "a stopped time: empty sessions go, booked and paying ones take nobody new" do
    book(@slots[0])
    book(@slots[1], "pending_payment")
    plan = follow(:stopped, edit: { published: false })
    assert_equal ids(@slots.drop(2)), ids(plan.deleted)
    assert_equal ids(@slots.first(2)), ids(plan.changed.select(&:closed_at))
    assert_equal 1, plan.kept_booked # somebody still paying isn't told
    assert_equal 0, follow(:stopped, edit: { published: false }, told: false).kept_booked
  end

  test "a deleted time: what stays leaves it and keeps its date" do
    book(@slots[0])
    @slots[1].update!(status: "cancelled")
    plan = follow(:deleted)
    assert_equal ids(@slots.drop(2)), ids(plan.deleted)
    assert_equal @slots.first(2).to_h { [ _1.id, [ nil, _1.starts_at ] ] }, plan.changed.to_h { [ _1.id, [ _1.rule_id, _1.rule_starts_at ] ] }
  end

  test "another sport: empty sessions follow, booked ones keep theirs and get it if they had none, others' are left" do
    @slots.each { _1.update!(sport_id: sport_id("tennis")) }
    @slots[0].update!(booked_count: 1)
    @slots[1].update!(booked_count: 1, sport_id: nil)
    @slots[2].update!(coach: @omar)
    assert_equal ids(@slots.drop(3) + [ @slots[1] ]), ids(follow(:given_other_sport, edit: { sport_id: sport_id("swimming") }).changed)
    assert_empty follow(:given_other_sport, edit: { sport_id: nil }).changed
  end

  test "private time never opens over an hour the coach is booked or being paid for" do
    private_time = weekly_with_sessions(kind: "private", at: "16:30", to: "17:30")
    book(@slots[0])
    book(@slots[1], "pending_payment")
    plan = follow(:week_saved, times: [ time_of(load_week, private_time) ])
    assert_equal coming(private_time).first(2).map(&:id).sort, ids(plan.changed)
    assert_equal [ "cancelled" ], plan.changed.map(&:status).uniq
  end

  def groups_saved(groups: [ @rule ], stopped: [])
    week = load_week
    follow(:groups_saved, groups: groups.map { time_of(week, _1) }, stopped: stopped.map { time_of(week, _1) }, times: week.times)
  end

  test "a group leaves out the hours its coach is booked for, at any branch, and says how many" do
    one_off = session(at: @slots[0].starts_at + 30.minutes, branch: @zayed)
    book(one_off)
    plan = groups_saved
    assert_equal [ [ @slots[0].id, "cancelled", Time.current ] ], plan.changed.map { [ _1.id, _1.status, _1.cancelled_at ] }
    assert_equal 1, plan.booked_private
  end

  test "another weekly group at the same hour isn't in the way, unless its session was moved there" do
    other = weekly_with_sessions(branch: @zayed)
    coming(other).first(2).each { book(_1) }
    coming(other)[1].update!(rescheduled_at: Time.current)
    assert_equal [ @slots[1].id ], groups_saved.changed.map(&:id)
    @provider.update!(kind: "gym")
    assert_empty groups_saved.changed
  end

  test "private times a group stopped are counted, with their booked sessions" do
    private_time = weekly_with_sessions(kind: "private", at: "18:00", to: "19:00")
    book(coming(private_time)[0])
    plan = groups_saved(stopped: [ private_time ])
    assert_equal [ 1, 1 ], [ plan.closed_private, plan.booked_private ]
  end

  test "a gym keeps every session as it is, apart from empty ones" do
    @provider.update!(kind: "gym")
    book(@slots[0])
    plan = follow(:stopped, edit: { published: false })
    assert_equal [ 7, [] ], [ plan.deleted.size, plan.changed ]
  end

  test "an admin's edit: empty sessions follow, booked ones stay and take the group's new seats" do
    book(@slots[0])
    plan = follow(:edited, edit: { capacity: 3 })
    assert_equal [ 8, [ 3 ] ], [ plan.changed.size, plan.changed.map(&:capacity).uniq ]
    assert_equal 1, plan.changed.find { _1.id == @slots[0].id }.booked_count
  end

  test "a group an admin turns into private time: empty sessions become private, a booked one stays as its client booked it" do
    book(@slots[0])
    plan = follow(:edited, edit: { kind: "private", capacity: nil })
    assert_equal ids(@slots.drop(1)), ids(plan.changed)
    assert_equal [ [ "private", 1 ] ], plan.changed.map { [ _1.kind, _1.capacity ] }.uniq
    assert_empty plan.deleted
  end

  test "private time an admin turns into a group: a booked hour gets the group's seats too, as before the layers" do
    hour = weekly_with_sessions(kind: "private", weekday: 1)
    booked = coming(hour).first.tap { book(_1) }
    week = load_week
    plan = ProviderApp::SessionService.new(week).follow([ [ :edited, { time: time_of(week, hour).with(kind: "group", capacity: 6) } ] ])
    kept, others = plan.changed.partition { _1.id == booked.id }
    assert_equal [ [ "private", 6, nil ] ], kept.map { [ _1.kind, _1.capacity, _1.closed_at ] }
    assert_equal [ [ "group", 6 ] ], others.map { [ _1.kind, _1.capacity ] }.uniq
  end

  test "saving without a change opens a closed session again" do
    @slots[0].update!(closed_at: 1.day.ago)
    plan = follow(:edited)
    assert_equal [ [], [], [ [ @slots[0].id, nil ] ] ], [ plan.added, plan.deleted, plan.changed.map { [ _1.id, _1.closed_at ] } ]
  end
end
