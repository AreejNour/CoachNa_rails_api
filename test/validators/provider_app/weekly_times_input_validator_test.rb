require "test_helper"
require "support/weekly_times"

class ProviderApp::WeeklyTimesInputValidatorTest < ActiveSupport::TestCase
  include WeeklyTimes

  Place = Struct.new(:id)
  BRANCH, COACH = Array.new(2) { Place.new(SecureRandom.uuid) }

  def week(days = { 0 => [ "17:00", "19:00" ] }, **) = ask_week(days, coach: COACH, branch: BRANCH, **)
  def group(days = [ 0 ], **) = ask_group(days, coach: COACH, branch: BRANCH, **)
  def input(**sent) = assert_no_trips { read_input(**sent) }
  def refused(**sent) = assert_refused(400, "validation failed") { input(**sent) }

  test "the request as clean values" do
    id = SecureRandom.uuid
    read = input(week: week(busy: [ { weekday: 0, start: "18:00" } ], audience: "kids", sport: "tennis"),
                 groups: [ group([ 1, 3 ], of: [ Place.new(id.upcase) ], at: "09:05", to: "10:00", seats: 10, memberSeats: 4, sport: "") ])
    assert_equal [ BRANCH.id, COACH.id, [ id ], [] ], [ read.branch_id, read.coach_id, read.time_ids, read.deleted_time_ids ]
    assert_equal [ 60, "kids", { 0 => [ [ 1020, 1140 ] ] }, [ [ 0, 1080 ] ] ], [ read.week.session_minutes, read.week.audience, read.week.days, read.week.busy ]
    assert_equal [ [], [ [ 0, 1020, 1140, "tennis" ] ] ], [ read.week.range_audiences, read.week.range_sports ]
    group = read.groups.sole
    assert_equal [ [ 1, 3 ], 545, 600, 10, 4, nil, false ], [ group.weekdays, group.from, group.to, group.seats, group.member_seats, group.sport, group.deleted? ]
  end

  test "a group with no day left is being deleted" do
    id = SecureRandom.uuid
    assert_equal [ id ], input(groups: [ group([], of: [ Place.new(id) ]), group ]).deleted_time_ids
  end

  test "the owner may be nobody in one part and somebody in another" do
    assert_equal COACH.id, input(week: week.merge(coachId: nil), groups: [ group ]).coach_id
    assert_nil input(groups: [ group.merge(coachId: "") ]).coach_id
  end

  test "something to save, and not too much" do
    refused
    refused(week: "x")
    refused(groups: "x")
    refused(groups: [ 1 ])
    refused(groups: [ group ] * 21)
    assert_equal 20, input(groups: [ group ] * 20).groups.size
  end

  test "one branch, one coach, and no weekly time in two groups" do
    time = Place.new(SecureRandom.uuid)
    refused(week: week, groups: [ group.merge(branchId: SecureRandom.uuid) ])
    refused(week: week, groups: [ group.merge(coachId: SecureRandom.uuid) ])
    refused(groups: [ group(of: [ time ]), group([ 1 ], of: [ time ]) ])
  end

  test "the private week" do
    range = { start: "10:00", end: "12:00" }
    bad = [ { sessionMinutes: 50 }, { audience: "x" }, { audience: nil }, { days: nil }, { days: [ 1 ] }, { busy: "x" }, { busy: [ { weekday: 0, start: "18:10" } ] },
            { days: [ { weekday: 7, ranges: [ range ] } ] }, { days: [ { weekday: 1, ranges: [] } ] }, { days: [ { weekday: 1, ranges: [ range ] } ] * 2 },
            { days: [ { weekday: 1, ranges: [ range, { start: "11:45", end: "13:00" } ] } ] }, { days: [ { weekday: 1, ranges: [ { start: "12:00", end: "12:00" } ] } ] },
            { days: [ { weekday: 1, ranges: [ { start: "12:10", end: "13:00" } ] } ] }, { days: [ { weekday: 1, ranges: [ range.merge(audience: "x") ] } ] },
            { days: [ { weekday: 1, ranges: [ range.merge(sport: "x") ] } ] }, { days: [ { weekday: 1, ranges: Array.new(5) { { start: "1#{_1}:00", end: "1#{_1}:30" } } } ] } ]
    bad.each { |change| refused(week: week.merge(change)) }
    assert_equal({}, input(week: week({})).week.days)
    touching = [ range, { start: "12:00", end: "13:00" } ]
    assert_equal({ 1 => [ [ 600, 720 ], [ 720, 780 ] ] }, input(week: week.merge(days: [ { weekday: 1, ranges: touching } ])).week.days)
  end

  test "a group" do
    bad = [ { weekdays: nil }, { weekdays: [] }, { weekdays: [ 0, 0 ] }, { weekdays: [ 7 ] }, { weekdays: [ "1" ] }, { seats: 0 }, { seats: 1001 }, { seats: "8" }, { memberSeats: 9 },
            { memberSeats: -1 }, { startTime: "18:00" }, { startTime: "24:00" }, { endTime: nil }, { audience: nil }, { audience: "x" }, { sport: "x" }, { sport: " " }, { sport: [] }, { ruleIds: "x" }, { ruleIds: [ 1 ] } ]
    bad.each { |change| refused(groups: [ group.merge(change) ]) }
    assert_equal 8, input(groups: [ group(memberSeats: 8) ]).groups.sole.member_seats
  end
end
