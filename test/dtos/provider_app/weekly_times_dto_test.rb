require "test_helper"
require "support/weekly_times"

class ProviderApp::WeeklyTimesDtoTest < ActiveSupport::TestCase
  include WeeklyTimes

  setup do
    freeze_time
    make_place
  end

  test "weekly times and sessions by name, without a query" do
    rule = weekly(at: "17:30", to: "19:00", member_seats: 2, sport_id: sport_id("swimming"), note: "x")
    slot = session(rule, rescheduled_at: 1.hour.ago)
    book(slot)
    loaded = load_context
    week = assert_no_trips { ProviderApp::WeeklyTimesDto.new(loaded, provider: @provider, user: @owner) }
    time = week.times.sole
    assert_equal [ rule.id, 1050, 1140, 5400, 8, 2, sport_id("swimming"), "x", true ], [ time.id, time.from, time.to, time.seconds, time.capacity, time.member_seats, time.sport_id, time.note, time.published ]
    one = week.sessions.sole
    assert_equal [ slot.id, rule.id, true, true, true, false, true ], [ one.id, one.rule_id, one.open?, one.booked?, one.held?, one.untouched?, one.moved? ]
  end

  test "held, booked and untouched, from the bookings and the seats taken" do
    paying, left = session, session(at: 4.days.from_now)
    Booking.create!(client: @client, slot: paying, subscription_id: @sub.id, provider_id: @provider.id, status: "pending_payment")
    book(left, "cancelled")
    seat = session(at: 5.days.from_now, booked_count: 1)
    said = load_week.sessions.to_h { [ _1.id, [ _1.booked?, _1.held?, _1.untouched? ] ] }
    assert_equal({ paying.id => [ false, true, false ], left.id => [ false, false, false ], seat.id => [ false, true, false ] }, said)
  end

  # A4: at an academy no coach is nobody's, and the owner's own times carry the owner's id; a private coach is still both.
  test "the owner is one coach under two names at a private coach; at an academy only their id; anyone else is only themselves" do
    assert_equal [ @owner.id ], load_week(coach: nil).coach_ids
    assert_equal [ @owner.id ], load_week(coach: @owner).coach_ids
    assert_equal [ @sara.id ], load_week.coach_ids
    @provider.update_columns(kind: "trainer")
    assert_equal [ nil, @owner.id ], load_week(coach: nil).coach_ids
    assert_equal [ nil, @owner.id ], load_week(coach: @owner).coach_ids
  end

  test "whether the coach works at the branch, as today's check says" do
    [ [ @sara, @main ], [ @sara, @zayed ], [ @omar, @main ], [ nil, @main ], [ nil, @zayed ] ].each do |coach, branch|
      assert_equal ProviderApp::CoachBranches.assigned?(coach, branch.id, provider: @provider), load_week(coach: coach, branch: branch).coach_works_here?
    end
    @owner.update!(status: "removed")
    assert_not load_week(coach: nil).coach_works_here?
  end

  test "what a user may do where: the owner everything, staff what their role at that branch says" do
    @omar.user_branch_roles.create!(role: Role.create!(provider: @provider, name: "Desk", permissions: %w[schedule.manage]), branch: @main)
    week = load_week(user: @omar)
    said = [ [ "schedule.manage", @main ], [ "branch.edit", @main ], [ "schedule.manage", @zayed ] ].map { |key, branch| week.allows?(key, branch.id) }
    assert_equal [ true, false, false ], said
    assert load_week.allows?("branch.edit", @zayed.id)
  end

  test "the answer: by weekday and hour, as AvailabilityRuleJson writes them" do
    late, early, monday = weekly(at: "19:00", to: "20:00"), weekly, weekly(weekday: 1, at: "08:00", to: "09:00")
    week = load_week
    result = ProviderApp::SaveWeeklyTimesOrchestrator::Result.new(times: week.times, kept_booked: 1, closed_private: 2, booked_private: 3, sport_keys: week.sport_keys)
    json = assert_no_trips { ProviderApp::WeeklyTimesResponseDto.new(result).as_json }
    # Reloaded: C's kinds/audiences/at_once/group_size are filled by the database (availability_rules_mirror, 0134).
    assert_equal [ early, late, monday ].map { ProviderApp::AvailabilityRuleJson.call(_1.reload) }, json[:rules]
    assert_equal [ 1, 2, 3 ], json.values_at(:keptBooked, :closedPrivate, :bookedPrivate)
  end
end
