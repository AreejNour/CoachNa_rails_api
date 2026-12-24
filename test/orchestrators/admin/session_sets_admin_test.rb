require "test_helper"
require "support/admin_weekly_times"

# Sessions at once, S-Q5 (owner 2026-12-24, mockup "Admin · Weekly schedule"): the admin sees a set's sessions in one box, edits
# each, adds a session to the time, removes one; a new set is made in the coach app only.
class Admin::SessionSetsAdminTest < ActionDispatch::IntegrationTest
  include AdminWeeklyTimes

  setup do
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
    CoachBranch.find_or_create_by!(gym_user_id: @omar.id, branch_id: @main.id)
    sessions = [ { ruleIds: [], coachId: @sara.id, kinds: %w[group], audiences: %w[mixed], groupSize: 6, memberSeats: 0 },
                 { ruleIds: [], coachId: @omar.id, kinds: %w[group], audiences: %w[women], groupSize: 4, memberSeats: 0 },
                 { ruleIds: [], coachId: nil, kinds: %w[group], audiences: %w[men], groupSize: 5, memberSeats: 0 } ]
    save(groups: [ { ruleIds: [], branchId: @main.id, weekdays: [ 0 ], startTime: "17:00", endTime: "18:00", sport: "swimming", sessions: sessions } ])
    @set = AvailabilityRule.where(provider_id: @provider.id).order(:set_place).to_a
    @admin = AdminUser.create!(email: "sets@coachna.app", name: "Team", password: "Secret123")
  end

  def rows = AvailabilityRule.uncached { AvailabilityRule.where(provider_id: @provider.id).order(:set_place).to_a }
  def to_set(**) = { set_id: @set.first.set_id, set_with: @set.map(&:id), sport: "swimming", **}

  def refused(message, &)
    error = assert_raises(ApiError, &)
    assert_equal message, error.message
  end

  test "a session added to the time joins its set as the next place, Decide later, with its sessions" do
    change(:create, **to_set(coach_id: "later", audience: "kids"))
    added = rows.last
    assert_equal [ @set.first.set_id, 4, nil, "kids" ], [ added.set_id, added.set_place, added.coach_id, added.audience ]
    assert_equal 8, coming(added).size
  end

  test "a coach already in the set, another start, or a stale page: refused" do
    refused("coach twice") { change(:create, **to_set(coach_id: @omar.id)) }
    refused("set time") { change(:create, **to_set(coach_id: "later", start_time: "18:00", end_time: "19:00")) }
    gone = SecureRandom.uuid # a page that still lists a session removed since
    refused("set not found") { change(:create, **to_set(coach_id: "later", set_with: [ *@set.map(&:id), gone ])) }
    assert_equal 3, rows.size
  end

  test "a session of a set is edited on its own; it keeps the time's start" do
    second = @set.second
    change(:update, second, **to_set(set_with: [ @set.first.id, @set.last.id ], capacity: "6", audience: "women"))
    assert_equal [ 6, @set.first.set_id, 2 ], second.reload.then { [ _1.capacity, _1.set_id, _1.set_place ] }
    refused("set time") { change(:update, second, **to_set(set_with: [ @set.first.id, @set.last.id ], start_time: "17:30", end_time: "18:30")) }
  end

  # One start per time (owner 2026-12-24, S-Q3: the same start only), as the coach app's save.
  test "a second time at the set's start is refused; 17:30 and a session added to the set are not" do
    refused("start taken") { change(:create, coach_id: @sara.id, sport: "swimming") }
    assert_equal 3, rows.size
    change(:create, coach_id: @sara.id, sport: "swimming", start_time: "17:30", end_time: "18:30")
    assert_equal 4, rows.size
    change(:create, **to_set(coach_id: "later", audience: "kids"))
    assert_equal 5, rows.size
  end

  test "moving a time to another time's start is refused, and changing it in place is not" do
    change(:create, coach_id: @sara.id, sport: "swimming", start_time: "19:00", end_time: "20:00")
    other = rows.find { _1.start_time.strftime("%H:%M") == "19:00" }
    refused("start taken") { change(:update, other, start_time: "17:00", end_time: "18:00") }
    assert_equal "19:00", other.reload.start_time.strftime("%H:%M")
    change(:update, other, capacity: "6")
    assert_equal 6, other.reload.capacity
  end

  test "the schedule shows a set in one box, each session with its actions; one session left is a normal slot" do
    post "/admin/login", params: { email: "sets@coachna.app", password: "Secret123" }
    get admin_provider_schedule_path(@provider)
    assert_response :success
    assert_includes response.body, "3 sessions at once"
    assert_includes response.body, "<strong>Session 3</strong>"
    assert_includes response.body, "Decide later"
    assert_includes response.body, "Add a session to this time"
    assert_includes response.body, "is created in the coach app"
    assert_select ".schedule-set .schedule-set-row .schedule-actions", 3

    get new_admin_provider_rule_path(@provider, set_id: @set.first.set_id)
    assert_response :success
    assert_select "input[name='rule[set_id]'][value='#{@set.first.set_id}']"
    assert_select "input[name='rule[set_with][]']", 3
    assert_select "option[value='later'][selected]", text: "Decide later"

    change(:destroy, @set.second)
    change(:destroy, @set.third)
    ActiveRecord::Base.lease_connection.clear_query_cache # the writer's plain SQL leaves this test's query cache as it was
    get admin_provider_schedule_path(@provider)
    assert_not_includes response.body, "is created in the coach app"
    assert_select ".schedule-set", 0
  end
end
