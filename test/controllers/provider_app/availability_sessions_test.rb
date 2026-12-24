require "test_helper"
require "support/trips"

class ProviderApp::AvailabilitySessionsTest < ActionDispatch::IntegrationTest
  include Trips

  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "approved")
    @branch   = Branch.create!(provider: @provider, name: "Branch", status: "active", session_minutes: 60)
    @owner    = GymUser.create!(provider: @provider, name: "Owner", phone: "+201099880031", password_hash: HASH,
                                is_owner: true, status: "active")
    give_sports(@provider, "swimming")
    @token = ProviderApp::AccessToken.sign(@owner.id)
  end

  def data = response.parsed_body["data"]
  def rules(kind) = @provider.availability_rules.where(kind: kind).order(:weekday, :start_time)

  def week(*days, **over)
    { branchId: @branch.id, coachId: nil, sessionMinutes: 60, audience: "mixed", busy: [],
      days: days.map { |weekday, start, finish, audience| { weekday: weekday, ranges: [ { start: start, end: finish, audience: audience || "mixed" } ] } } }.merge(over)
  end

  def group(**over)
    { ruleIds: [], branchId: @branch.id, coachId: nil, weekdays: [ 0, 2 ], startTime: "17:00", endTime: "18:00",
      audience: "women", seats: 8, memberSeats: 2 }.merge(over)
  end

  def save(week: nil, groups: [], token: @token)
    put "/provider/availability/sessions", params: { week: week, groups: groups }, headers: { "Authorization" => "Bearer #{token}" }, as: :json
  end

  test "saves the private week and two groups together" do
    save(week: week([ 5, "10:00", "13:00", "kids" ]), groups: [ group, group(startTime: "19:00", endTime: "20:00", audience: "mixed", seats: 10, memberSeats: 0) ])
    assert_response :ok
    assert_equal [ [ 5, "kids", true ] ] * 3, rules("private").map { [ _1.weekday, _1.audience, _1.published ] }
    assert_equal [ [ 0, 6 ], [ 0, 10 ], [ 2, 6 ], [ 2, 10 ] ], rules("group").map { [ _1.weekday, _1.capacity ] }
    assert_equal 7, data["rules"].size
  end

  test "one bad group saves nothing" do
    assert_no_difference -> { AvailabilityRule.count } do
      save(week: week([ 5, "10:00", "13:00" ]), groups: [ group, group(seats: 0) ])
      assert_response :bad_request
    end
  end

  test "a refusal halfway through undoes what was saved before it" do
    # An academy whose coaching owner teaches two sports: each group has to say which.
    @provider.update!(kind: "academy")
    @owner.update!(coaches: true)
    CoachBranch.create!(gym_user: @owner, branch: @branch)
    [ @provider, @owner ].each { give_sports(_1, "swimming", "tennis") }
    assert_no_difference -> { AvailabilityRule.count } do
      save(groups: [ group(sport: "swimming"), group(startTime: "19:00", endTime: "20:00") ])
      assert_response :bad_request
      assert_equal "sport required", response.parsed_body["error"]
    end
  end

  test "a group inside the private time sent with it closes those sessions" do
    save(week: week([ 0, "17:00", "19:00" ]), groups: [ group(weekdays: [ 0 ]) ])
    assert_response :ok
    assert_equal 1, data["closedPrivate"]
    assert_equal [ false, true ], rules("private").pluck(:published)
  end

  test "a group turned into private time at the same hour opens the sessions" do
    save(groups: [ group(weekdays: [ 0 ]) ])
    old = rules("group").sole
    save(week: week([ 0, "17:00", "18:00" ]), groups: [ group(ruleIds: [ old.id ], weekdays: []) ])
    assert_response :ok
    assert_empty rules("group")
    assert_equal [ true ], rules("private").pluck(:published)
  end

  test "groups alone leave the private week untouched" do
    save(week: week([ 5, "10:00", "13:00" ]))
    before = rules("private").pluck(:id)
    save(groups: [ group ])
    assert_response :ok
    assert_equal before, rules("private").pluck(:id)
  end

  test "nothing to save, too many groups, or two places at once are refused" do
    other = Branch.create!(provider: @provider, name: "Other", status: "active")
    save
    assert_response :bad_request
    save(groups: [ group ] * 21)
    assert_response :bad_request
    save(week: week([ 5, "10:00", "13:00" ]), groups: [ group(branchId: other.id) ])
    assert_response :bad_request
    assert_empty @provider.availability_rules
  end

  test "an academy owner saves private time and groups together for another coach, but not for two coaches at once" do
    @provider.update!(kind: "academy")
    give_sports(@provider, "swimming")
    sara, omar = [ [ "Sara", "+201099880041" ], [ "Omar", "+201099880042" ] ].map do |name, phone|
      GymUser.create!(provider: @provider, name: name, phone: phone, password_hash: HASH, status: "active").tap { CoachBranch.create!(gym_user: _1, branch: @branch); give_sports(_1, "swimming") }
    end
    save(week: week([ 5, "10:00", "12:00" ], coachId: sara.id), groups: [ group(coachId: sara.id) ])
    assert_response :ok
    assert_equal [ sara.id ], @provider.availability_rules.distinct.pluck(:coach_id)
    assert_equal 4, data["rules"].size

    assert_no_difference -> { AvailabilityRule.count } do
      save(groups: [ group(coachId: sara.id, startTime: "19:00", endTime: "20:00"), group(coachId: omar.id) ])
      assert_response :bad_request
    end
  end

  test "an academy: the owner may save where the coach works, a coach may not save at all" do
    academy = give_sports(Provider.create!(name: "Academy", kind: "academy", status: "approved"), "swimming")
    main, zayed = %w[Main Zayed].map { Branch.create!(provider: academy, name: _1, status: "active") }
    owner = GymUser.create!(provider: academy, name: "Owner", phone: "+201099880032", password_hash: HASH, is_owner: true, coaches: true, status: "active")
    sara = GymUser.create!(provider: academy, name: "Sara", phone: "+201099880033", password_hash: HASH, coaches: true, status: "active")
    sara.coach_branches.create!(branch_id: main.id)
    give_sports(sara, "swimming")
    token = ProviderApp::AccessToken.sign(owner.id)

    save(groups: [ group(branchId: zayed.id, coachId: sara.id) ], token: token)
    assert_response :conflict
    assert_equal "coach not at this branch", response.parsed_body["error"]
    save(groups: [ group(branchId: main.id, coachId: sara.id) ], token: token)
    assert_response :ok
    save(groups: [ group(branchId: main.id, coachId: sara.id) ], token: ProviderApp::AccessToken.sign(sara.id))
    assert_response :forbidden
  end

  test "a save takes the same few trips to the database, whatever its size" do
    # 8 with the sets read (the "same start" check, S-Q2, approved 2026-12-24).
    assert_equal 8, trips { save(groups: [ group(weekdays: [ 0 ], startTime: "07:00", endTime: "08:00") ]) }.size
    many = Array.new(10) { |i| group(weekdays: (0..6).to_a, startTime: format("%02d:00", 9 + i), endTime: format("%02d:00", 10 + i)) }
    assert_equal 8, trips { save(groups: many) }.size
    assert_equal 71, rules("group").count
  end
end
