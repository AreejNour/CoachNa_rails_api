require "test_helper"

class ProviderApp::AvailabilityRulesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "incomplete")
    @branch   = Branch.create!(provider: @provider, name: "Branch", status: "active")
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

  def valid_params(**overrides)
    { branchId: @branch.id, kind: "private", weekday: 1, startTime: "09:00", endTime: "10:00", published: true }.merge(overrides)
  end

  def do_post(params, token: :default)
    tok = token == :default ? @token : token
    headers = tok ? { "Authorization" => "Bearer #{tok}" } : {}
    post "/provider/availability", params: params, headers: headers, as: :json
  end

  # --- index ---
  test "index returns the provider's rules and excludes other providers'" do
    mine = AvailabilityRule.create!(provider: @provider, branch: @branch, kind: "private", weekday: 1, start_time: "09:00", end_time: "10:00")
    other = Provider.create!(name: "Other", kind: "trainer", status: "incomplete")
    ob = Branch.create!(provider: other, name: "OB", status: "active")
    theirs = AvailabilityRule.create!(provider: other, branch: ob, kind: "private", weekday: 2, start_time: "09:00", end_time: "10:00")

    get "/provider/availability", headers: auth_headers, as: :json

    assert_response :ok
    ids = data["rules"].map { _1["id"] }
    assert_includes ids, mine.id
    assert_not_includes ids, theirs.id
  end

  # --- audience ---
  test "create accepts an audience and returns it" do
    do_post(valid_params(audience: "women"))
    assert_response :created
    assert_equal "women", data["rule"]["audience"]
  end

  test "create defaults audience to mixed" do
    do_post(valid_params)
    assert_response :created
    assert_equal "mixed", data["rule"]["audience"]
  end

  test "create rejects an unknown audience with 400" do
    do_post(valid_params(audience: "adults"))
    assert_response :bad_request
  end

  test "update to a new audience regenerates unbooked slots only" do
    do_post(valid_params(audience: "women"))
    id = data["rule"]["id"]
    booked = AvailabilityRule.find(id).session_slots.order(:starts_at).first
    booked.update!(booked_count: 1)

    patch "/provider/availability/#{id}", params: valid_params(audience: "men"), headers: auth_headers, as: :json

    assert_response :ok
    assert_equal "men", data["rule"]["audience"]
    assert_equal "women", booked.reload.audience
    regenerated = AvailabilityRule.find(id).session_slots.where.not(id: booked.id)
    assert regenerated.count.positive?
    assert regenerated.all? { _1.audience == "men" }
  end

  test "update without audience keeps the rule's audience and regenerated slots" do
    do_post(valid_params(audience: "women"))
    id = data["rule"]["id"]

    patch "/provider/availability/#{id}", params: valid_params(startTime: "11:00", endTime: "12:00"), headers: auth_headers, as: :json

    assert_response :ok
    assert_equal "women", data["rule"]["audience"]
    slots = AvailabilityRule.find(id).session_slots
    assert slots.count.positive?
    assert slots.all? { _1.audience == "women" }
  end

  # --- create ---
  test "create a private rule returns 201 and materializes slots when published" do
    do_post(valid_params)
    assert_response :created
    rule = data["rule"]
    assert_equal "private", rule["kind"]
    assert_equal "09:00", rule["startTime"]
    assert_equal true, rule["published"]
    assert SessionSlot.where(rule_id: rule["id"]).count.positive?
  end

  test "create group without capacity returns 400" do
    do_post(valid_params(kind: "group", capacity: nil, published: false))
    assert_failure :bad_request, "validation failed"
  end

  test "create private with capacity returns 400" do
    do_post(valid_params(capacity: 3))
    assert_failure :bad_request, "validation failed"
  end

  test "create with startTime not before endTime returns 400" do
    do_post(valid_params(startTime: "10:00", endTime: "09:00"))
    assert_failure :bad_request, "validation failed"
  end

  test "create with unknown branchId returns 404" do
    do_post(valid_params(branchId: "00000000-0000-0000-0000-000000000000"))
    assert_failure :not_found, "branch not found"
  end

  test "create when provider status is suspended returns 409" do
    @provider.update!(status: "suspended")
    do_post(valid_params)
    assert_failure :conflict, "schedule not editable in current state"
  end

  test "while CoachNa reviews them, a private coach or academy may; a gym not" do
    @provider.update!(status: "pending_review")
    do_post(valid_params)
    assert_response :created
    @provider.update!(kind: "gym")
    do_post(valid_params(weekday: 2))
    assert_failure :conflict, "schedule not editable in current state"
  end

  test "create when provider status is approved is allowed" do
    @provider.update!(status: "approved")
    do_post(valid_params)
    assert_response :created
  end

  test "create by non-owner staff without schedule.manage returns 403" do
    staff = GymUser.create!(provider: @provider, name: "Staff", phone: "+201099880022",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S", is_owner: false, status: "active")
    do_post(valid_params, token: ProviderApp::AccessToken.sign(staff.id))
    assert_failure :forbidden, "forbidden"
  end

  test "create without token returns 401" do
    do_post(valid_params, token: nil)
    assert_failure :unauthorized, "unauthorized"
  end

  # --- update ---
  test "update changes the time and regenerates slots at the new time" do
    rule = AvailabilityRule.create!(provider: @provider, branch: @branch, kind: "private", weekday: 1, start_time: "09:00", end_time: "10:00", published: true)
    ProviderApp::SlotGenerator.materialize_rule(rule)

    patch "/provider/availability/#{rule.id}",
      params: valid_params(startTime: "14:00", endTime: "15:00"), headers: auth_headers, as: :json

    assert_response :ok
    assert_equal "14:00", data["rule"]["startTime"]
    assert rule.session_slots.reload.any?
    assert rule.session_slots.all? { |s| s.starts_at.in_time_zone(ProviderApp::ScheduleTime::ZONE).hour == 14 }
  end

  test "update another provider's rule returns 404" do
    other = Provider.create!(name: "Other", kind: "trainer", status: "incomplete")
    ob = Branch.create!(provider: other, name: "OB", status: "active")
    theirs = AvailabilityRule.create!(provider: other, branch: ob, kind: "private", weekday: 2, start_time: "09:00", end_time: "10:00")
    patch "/provider/availability/#{theirs.id}", params: valid_params, headers: auth_headers, as: :json
    assert_failure :not_found, "not found"
  end

  # --- publish ---
  test "publish toggles published and materializes" do
    rule = AvailabilityRule.create!(provider: @provider, branch: @branch, kind: "private", weekday: 1, start_time: "09:00", end_time: "10:00", published: false)
    patch "/provider/availability/#{rule.id}/publish", params: { published: true }, headers: auth_headers, as: :json
    assert_response :ok
    assert_equal true, data["rule"]["published"]
    assert rule.session_slots.reload.count.positive?
  end

  # --- destroy ---
  test "destroy purges future slots and deletes the rule" do
    rule = AvailabilityRule.create!(provider: @provider, branch: @branch, kind: "private", weekday: 1, start_time: "09:00", end_time: "10:00", published: true)
    ProviderApp::SlotGenerator.materialize_rule(rule)

    delete "/provider/availability/#{rule.id}", headers: auth_headers, as: :json

    assert_response :ok
    assert_not AvailabilityRule.exists?(rule.id)
    assert_equal 0, SessionSlot.where(rule_id: rule.id).count
  end
  test "a removed coach cannot be given a slot" do
    gone = GymUser.create!(provider: @provider, name: "Gone", phone: "+201044440001", status: "removed")
    do_post(valid_params(coachId: gone.id))

    assert_failure 404, "coach not found"
  end

  test "an invited coach can be given a slot" do
    invited = GymUser.create!(provider: @provider, name: "Sara", phone: "+201044440002", status: "invited")
    do_post(valid_params(coachId: invited.id))

    assert_response :created
    assert_equal invited.id, data["rule"]["coachId"]
  end

  # --- academy: coach must be assigned to the branch ---
  def academy_setup(owner_coaches: true)
    @acad = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved", sports: %w[swimming])
    @main = Branch.create!(provider: @acad, name: "Main", status: "active")
    @zayed = Branch.create!(provider: @acad, name: "Zayed", status: "active")
    hash = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S"
    @acad_owner = GymUser.create!(provider: @acad, name: "Owner", phone: "+201012360099", password_hash: hash,
                                  is_owner: true, coaches: owner_coaches, status: "active")
    @sara = GymUser.create!(provider: @acad, name: "Sara", phone: "+201012360001", password_hash: hash,
                            coaches: true, status: "active")
    @sara.coach_branches.create!(branch_id: @main.id)
    @acad_owner.coach_branches.create!(branch_id: @main.id) if owner_coaches
    @acad_token = ProviderApp::AccessToken.sign(@acad_owner.id)
  end

  def acad_post(**overrides)
    post "/provider/availability", params: valid_params(branchId: @main.id, **overrides),
         headers: { "Authorization" => "Bearer #{@acad_token}" }, as: :json
  end

  test "rule for Sara at Zayed is 409" do
    academy_setup
    acad_post(branchId: @zayed.id, coachId: @sara.id)
    assert_failure :conflict, "coach not at this branch"
  end

  test "rule for Sara at Main is 201" do
    academy_setup
    acad_post(coachId: @sara.id)
    assert_response :created
  end

  test "null-coach rule at Zayed is 409 (owner not assigned there)" do
    academy_setup
    acad_post(branchId: @zayed.id)
    assert_failure :conflict, "coach not at this branch"
  end

  test "null-coach rule at Main is 201" do
    academy_setup
    acad_post
    assert_response :created
  end

  test "null-coach rule when owner isn't coaching and has no assignments is 409" do
    academy_setup(owner_coaches: false)
    acad_post
    assert_failure :conflict, "coach not at this branch"
  end

  test "updating a rule's time only skips the check" do
    academy_setup
    rule = AvailabilityRule.create!(provider: @acad, branch: @zayed, coach_id: @sara.id, kind: "private",
                                    weekday: 1, start_time: "09:00", end_time: "10:00")
    patch "/provider/availability/#{rule.id}",
          params: valid_params(branchId: @zayed.id, coachId: @sara.id, startTime: "11:00", endTime: "12:00"),
          headers: { "Authorization" => "Bearer #{@acad_token}" }, as: :json
    assert_response :ok
  end

  test "moving a rule to an unassigned branch is 409" do
    academy_setup
    rule = AvailabilityRule.create!(provider: @acad, branch: @main, coach_id: @sara.id, kind: "private",
                                    weekday: 1, start_time: "09:00", end_time: "10:00")
    patch "/provider/availability/#{rule.id}", params: valid_params(branchId: @zayed.id, coachId: @sara.id),
          headers: { "Authorization" => "Bearer #{@acad_token}" }, as: :json
    assert_failure :conflict, "coach not at this branch"
  end

  test "private coach rules are unaffected" do
    assert_equal 0, CoachBranch.count
    do_post(valid_params)
    assert_response :created
  end

  test "create with a branch of another provider returns 404 branch not found" do
    other = Provider.create!(name: "Other Rules", kind: "trainer", status: "incomplete")
    ob = Branch.create!(provider: other, name: "OB", status: "active")
    do_post(valid_params(branchId: ob.id))
    assert_failure :not_found, "branch not found"
  end
end
