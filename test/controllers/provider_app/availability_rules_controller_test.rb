require "test_helper"

class ProviderApp::AvailabilityRulesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "incomplete")
    @branch   = Branch.create!(provider: @provider, name: "Branch", status: "active")
    give_sports(@provider, "swimming")
    @gym_user = GymUser.create!(
      provider: @provider, name: "Owner", phone: "+201099880011",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S",
      is_owner: true, status: "active"
    )
    @token = ProviderApp::AccessToken.sign(@gym_user.id)
  end

  def auth_headers = { "Authorization" => "Bearer #{@token}" }
  def data = response.parsed_body["data"]

  def assert_failure(status, message)
    assert_response status
    assert_equal({ "success" => false, "error" => message }, response.parsed_body)
  end

  # One weekly group of the owner, as the coach app's schedule saves it.
  def save(token: :default, **group)
    tok = token == :default ? @token : token
    body = { groups: [ { ruleIds: [], branchId: @branch.id, coachId: nil, weekdays: [ 1 ], startTime: "09:00", endTime: "10:00", audience: "mixed", seats: 6, memberSeats: 0 }.merge(group) ] }
    put "/provider/availability/sessions", params: body, headers: (tok ? { "Authorization" => "Bearer #{tok}" } : {}), as: :json
  end

  # --- index ---
  test "index returns the provider's rules and excludes other providers'" do
    mine = AvailabilityRule.create!(provider: @provider, branch: @branch, kind: "private", weekday: 1, start_time: "09:00", end_time: "10:00", sport_id: sport_id("swimming"))
    other = Provider.create!(name: "Other", kind: "trainer", status: "incomplete")
    ob = Branch.create!(provider: other, name: "OB", status: "active")
    give_sports(other, "swimming")
    theirs = AvailabilityRule.create!(provider: other, branch: ob, kind: "private", weekday: 2, start_time: "09:00", end_time: "10:00", sport_id: sport_id("swimming"))

    get "/provider/availability", headers: auth_headers, as: :json

    assert_response :ok
    ids = data["rules"].map { _1["id"] }
    assert_includes ids, mine.id
    assert_not_includes ids, theirs.id
  end

  # --- who may save ---
  test "an unknown branch is 404" do
    save(branchId: "00000000-0000-0000-0000-000000000000")
    assert_failure :not_found, "branch not found"
  end

  test "a suspended place can't change its schedule" do
    @provider.update!(status: "suspended")
    save
    assert_failure :conflict, "schedule not editable in current state"
  end

  test "while CoachNa reviews them, a private coach or academy may; a gym not" do
    @provider.update!(status: "pending_review")
    save
    assert_response :ok
    @provider.update!(kind: "gym")
    save(weekdays: [ 2 ])
    assert_failure :conflict, "schedule not editable in current state"
  end

  test "staff without schedule.manage are refused" do
    staff = GymUser.create!(provider: @provider, name: "Staff", phone: "+201099880022",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S", is_owner: false, status: "active")
    save(token: ProviderApp::AccessToken.sign(staff.id))
    assert_failure :forbidden, "forbidden"
  end

  test "without a token: 401" do
    save(token: nil)
    assert_failure :unauthorized, "unauthorized"
  end

  test "a removed coach can't be given a time; an invited one can" do
    gone = GymUser.create!(provider: @provider, name: "Gone", phone: "+201044440001", status: "removed")
    save(coachId: gone.id)
    assert_failure :not_found, "coach not found"
    invited = GymUser.create!(provider: @provider, name: "Sara", phone: "+201044440002", status: "invited", coaches: true)
    save(coachId: invited.id)
    assert_response :ok
    assert_equal [ invited.id ], data["rules"].map { _1["coachId"] }
  end
end
