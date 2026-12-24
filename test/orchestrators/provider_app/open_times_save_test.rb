require "test_helper"
require "support/weekly_times"

# C Task 1 (docs/superpowers/plans/2026-12-23-c-open-times.md): a weekly time can leave open whether its sessions are private or
# group and who they are for, and run several at once. Saving one makes `at_once` sessions per date, undecided when it is open.
# Runs only once migration 0134 is in (OpenTimes.ready?); before it the save is today's (open_times_fixed_compare_test.rb).
class ProviderApp::OpenTimesSaveTest < ActiveSupport::TestCase
  include WeeklyTimes

  setup do
    skip "migration 0134 not applied" unless ProviderApp::OpenTimes.ready?
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
    @provider.update!(audiences: %w[mixed women men]) if @provider.respond_to?(:audiences=)
  end

  def open(kinds = %w[private group], audiences = %w[mixed women men], at_once: 3, size: 6) = { kinds: kinds, audiences: audiences, atOnce: at_once, groupSize: size }
  def open_group(of: [], **o) = ask_group(of: of, seats: o.delete(:seats) || 6, open: open(*o.delete(:args) || [], **o))
  def saved_rule = AvailabilityRule.uncached { AvailabilityRule.where(provider_id: @provider.id).sole }
  def places(rule) = SessionSlot.uncached { SessionSlot.where(rule_id: rule.id).where(status: "open").order(:starts_at, :place).to_a }

  test "an open time (both kinds, three audiences, 3 at once, groups of 6) makes 3 undecided sessions on each of its 8 dates" do
    save(groups: [ open_group ])
    rule = saved_rule
    assert_equal [ %w[private group], %w[mixed women men], 3, 6 ], [ rule.kinds, rule.audiences, rule.at_once, rule.group_size ]
    assert rule.open?
    sessions = places(rule)
    assert_equal 24, sessions.size
    assert_equal 8, sessions.map(&:starts_at).uniq.size
    assert_equal [ [ 1, 2, 3 ] ], sessions.group_by(&:starts_at).values.map { _1.map(&:place) }.uniq
    assert_equal [ [ nil, nil, nil, 0, 0 ] ], sessions.map { [ _1.kind, _1.audience, _1.decided_at, _1.capacity, _1.booked_count ] }.uniq
  end

  test "a fixed time sent with open (one kind, one audience, 1 at once) is today's: one decided session per date" do
    save(groups: [ open_group(args: [ %w[group], %w[women] ], at_once: 1) ])
    rule = saved_rule
    assert_not rule.open?
    sessions = places(rule)
    assert_equal 8, sessions.size
    assert_equal [ [ "group", "women", 6, 1 ] ], sessions.map { [ _1.kind, _1.audience, _1.capacity, _1.place ] }.uniq
    assert sessions.all?(&:decided_at)
  end

  test "a fixed group run twice at once: two decided sessions per date, places 1 and 2" do
    save(groups: [ open_group(args: [ %w[group], %w[mixed] ], at_once: 2) ])
    sessions = places(saved_rule)
    assert_equal 16, sessions.size
    assert_equal [ [ "group", "mixed", 6 ] ], sessions.map { [ _1.kind, _1.audience, _1.capacity ] }.uniq
    assert_equal [ [ 1, 2 ] ], sessions.group_by(&:starts_at).values.map { _1.map(&:place) }.uniq
  end

  test "at once 3 to 1 while place 2 is booked: place 2 stays, the undecided others go" do
    save(groups: [ open_group ])
    rule = saved_rule
    first = places(rule).first(3)
    two = first.find { _1.place == 2 }
    SessionSlot.where(id: two.id).update_all(kind: "group", audience: "women", decided_at: Time.current, capacity: 6)
    book(two)
    save(groups: [ open_group(of: [ rule ], at_once: 1) ])
    on_that_date = places(rule).select { _1.starts_at == two.starts_at }
    assert_equal [ [ two.id, 2, "group", "women" ] ], on_that_date.map { [ _1.id, _1.place, _1.kind, _1.audience ] }
    others = places(rule).reject { _1.starts_at == two.starts_at }
    assert_equal 7, others.size
    assert_equal [ 1 ], others.map(&:place).uniq
  end

  test "a group that becomes open: its empty sessions become undecided; a booked one keeps what it is" do
    save(groups: [ ask_group(seats: 6) ])
    rule = saved_rule
    booked = places(rule).first
    book(booked)
    save(groups: [ open_group(of: [ rule ], at_once: 1) ])
    assert_equal [ "group", "mixed", 1 ], booked.reload.then { [ _1.kind, _1.audience, _1.booked_count ] }
    rest = places(rule) - [ booked ]
    assert_equal 7, rest.size
    assert_equal [ [ nil, nil, 0 ] ], rest.map { [ _1.kind, _1.audience, _1.capacity ] }.uniq
  end

  test "an open private week range: who it is for left open, two at once" do
    save(week: ask_week({ 1 => %w[09:00 10:00] }, open: { kinds: %w[private], audiences: %w[women men], atOnce: 2 }))
    rule = saved_rule
    assert_equal [ "private", %w[private], %w[women men], 2, nil ], [ rule.kind, rule.kinds, rule.audiences, rule.at_once, rule.group_size ]
    assert_equal [ [ nil, nil, 0 ] ], places(rule).map { [ _1.kind, _1.audience, _1.capacity ] }.uniq
    assert_equal 16, places(rule).size
  end

  test "member seats on an open time, a range left open on kind, and a women-only pool open on who it is for are refused" do
    assert_refused(400, "validation failed") { save(groups: [ ask_group(seats: 6, memberSeats: 2, open: open) ]) }
    assert_refused(400, "validation failed") { save(week: ask_week({ 1 => %w[09:00 10:00] }, open: open(%w[private group], %w[mixed]))) }
    assert_refused(400, "validation failed") { save(groups: [ ask_group(seats: 6, audience: "women", wholePlace: true, open: open(%w[group], %w[women men])) ]) }
    assert_equal 0, AvailabilityRule.where(provider_id: @provider.id).count
  end

  test "the weekly time's answer carries what it allows" do
    result = save(groups: [ open_group ])
    json = ProviderApp::AvailabilityRuleJson.call(result.times.sole, sport_keys: result.sport_keys)
    assert_equal({ kinds: %w[private group], audiences: %w[mixed women men], atOnce: 3, groupSize: 6, kind: "group", audience: "mixed", capacity: 6 },
                 json.slice(:kinds, :audiences, :atOnce, :groupSize, :kind, :audience, :capacity))
  end

  test "one statement count for 1 date and for many: saving an open time sends as many trips as a fixed one" do
    fixed = trips { save(groups: [ ask_group(seats: 6) ]) }.size
    AvailabilityRule.where(provider_id: @provider.id).find_each { SessionSlot.where(rule_id: _1.id).delete_all; _1.delete }
    open_trips = trips { save(groups: [ open_group ]) }.size
    assert_equal fixed, open_trips
  end
  test "an academy-wide open time: each branch's copy has its own 3 undecided places per date, with no coach" do
    @provider.update_columns(schedule_by: "academy")
    input = ProviderApp::WeeklyTimesInputValidator.call!(ActionController::Parameters.new(scope: "academy", groups: [
      { ruleIds: [], weekdays: [ 0 ], startTime: "10:00", endTime: "11:00", seats: 6, memberSeats: 0, sport: "swimming", open: open }
    ]).permit!, schedule_by: "academy")
    ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: Provider.find(@provider.id), user: @owner, input: input)
    copies = AvailabilityRule.uncached { AvailabilityRule.where(provider_id: @provider.id).order(:branch_id).to_a }
    assert_equal 2, copies.size
    assert_equal 1, copies.map(&:timetable_id).uniq.size
    copies.each do |copy|
      assert_equal [ nil, %w[private group], 3 ], [ copy.coach_id, copy.kinds, copy.at_once ]
      assert_equal 24, places(copy).size
      assert_equal [ [ copy.branch_id, nil, nil ] ], places(copy).map { [ _1.branch_id, _1.coach_id, _1.kind ] }.uniq
    end
  end

  test "the old session maker (SlotGenerator) makes the same: at_once places per date, undecided when open, once" do
    rule = weekly(kind: "group", kinds: %w[private group], audiences: %w[mixed women], at_once: 2, group_size: 6, capacity: 6)
    2.times { ProviderApp::SlotGenerator.materialize_rule(rule) }
    assert_equal 16, places(rule).size
    assert_equal [ [ nil, nil, 0, nil ] ], places(rule).map { [ _1.kind, _1.audience, _1.capacity, _1.decided_at ] }.uniq
    fixed = weekly(kind: "group", capacity: 4, weekday: 3)
    ProviderApp::SlotGenerator.materialize_rule(fixed)
    assert_equal [ [ "group", "mixed", 4, 1 ] ], places(fixed).map { [ _1.kind, _1.audience, _1.capacity, _1.place ] }.uniq
  end

end
