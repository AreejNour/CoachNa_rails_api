require "test_helper"

class ProviderApp::SlotsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "incomplete")
    @branch   = Branch.create!(provider: @provider, name: "Branch", status: "active")
    @gym_user = GymUser.create!(
      provider: @provider, name: "Owner", phone: "+201099881100",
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

  def slot(**attrs)
    SessionSlot.create!({ provider: @provider, branch: @branch, kind: "private",
      starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 1, status: "open" }.merge(attrs))
  end

  def valid_params(**overrides)
    { branchId: @branch.id, kind: "private",
      startsAt: 3.days.from_now.iso8601, endsAt: (3.days.from_now + 1.hour).iso8601 }.merge(overrides)
  end

  def do_post(params, token: :default)
    tok = token == :default ? @token : token
    headers = tok ? { "Authorization" => "Bearer #{tok}" } : {}
    post "/provider/slots", params: params, headers: headers, as: :json
  end

  # --- index ---
  test "index returns only open upcoming slots scoped to the provider" do
    open_future = slot(status: "open")
    cancelled   = slot(status: "cancelled")
    past        = slot(starts_at: 2.days.ago, ends_at: 2.days.ago + 1.hour)
    other = Provider.create!(name: "Other", kind: "trainer", status: "incomplete")
    ob = Branch.create!(provider: other, name: "OB", status: "active")
    theirs = SessionSlot.create!(provider: other, branch: ob, kind: "private", starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 1, status: "open")

    get "/provider/slots", headers: auth_headers, as: :json

    assert_response :ok
    ids = data["slots"].map { _1["id"] }
    assert_includes ids, open_future.id
    assert_not_includes ids, cancelled.id
    assert_not_includes ids, past.id
    assert_not_includes ids, theirs.id
  end

  test "index honours from and to window" do
    near = slot(starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour)
    far  = slot(starts_at: 20.days.from_now, ends_at: 20.days.from_now + 1.hour)

    get "/provider/slots?from=#{CGI.escape(1.day.from_now.iso8601)}&to=#{CGI.escape(5.days.from_now.iso8601)}", headers: auth_headers

    assert_response :ok
    ids = data["slots"].map { _1["id"] }
    assert_includes ids, near.id
    assert_not_includes ids, far.id
  end

  test "one-off slot without an offset is Cairo time; with Z it is unchanged" do
    do_post(valid_params(startsAt: "2027-07-11T18:00", endsAt: "2027-07-11T19:00"))
    assert_response :created
    assert_equal Time.utc(2027, 7, 11, 15, 0), SessionSlot.find(data["slot"]["id"]).starts_at

    do_post(valid_params(startsAt: "2027-07-11T18:00:00Z", endsAt: "2027-07-11T19:00:00Z"))
    assert_response :created
    assert_equal Time.utc(2027, 7, 11, 18, 0), SessionSlot.find(data["slot"]["id"]).starts_at
  end

  test "index from/to bare dates are read as Cairo days" do
    zone = ProviderApp::ScheduleTime::ZONE
    day = zone.today + 5 # a Cairo calendar day in the future
    inside  = slot(starts_at: zone.local(day.year, day.month, day.day, 0, 30), ends_at: zone.local(day.year, day.month, day.day, 1, 30))
    outside = slot(starts_at: zone.local(day.year, day.month, day.day, 0, 0) - 1.hour, ends_at: zone.local(day.year, day.month, day.day, 0, 0) - 30.minutes)
    get "/provider/slots?from=#{day.iso8601}&to=#{(day + 1).iso8601}", headers: auth_headers
    assert_response :ok
    ids = data["slots"].map { _1["id"] }
    assert_includes ids, inside.id
    assert_not_includes ids, outside.id
  end

  # --- audience ---
  test "one-off slot accepts an audience" do
    do_post(valid_params(audience: "kids"))
    assert_response :created
    assert_equal "kids", data["slot"]["audience"]
  end

  test "one-off slot defaults audience to mixed" do
    do_post(valid_params)
    assert_response :created
    assert_equal "mixed", data["slot"]["audience"]
  end

  test "one-off slot rejects an unknown audience with 400" do
    do_post(valid_params(audience: "adults"))
    assert_response :bad_request
  end

  # --- create one-off ---
  test "create a one-off slot returns 201 with rule_id nil and open status" do
    do_post(valid_params)
    assert_response :created
    s = data["slot"]
    assert_equal "open", s["status"]
    assert_equal 0, s["bookedCount"]
    assert_nil SessionSlot.find(s["id"]).rule_id
  end

  test "create group without capacity returns 400" do
    do_post(valid_params(kind: "group"))
    assert_failure :bad_request, "validation failed"
  end

  test "create with startsAt not before endsAt returns 400" do
    do_post(valid_params(startsAt: 5.days.from_now.iso8601, endsAt: 3.days.from_now.iso8601))
    assert_failure :bad_request, "validation failed"
  end

  test "create when provider status suspended returns 409" do
    @provider.update!(status: "suspended")
    do_post(valid_params)
    assert_failure :conflict, "schedule not editable in current state"
  end

  test "create by non-owner staff without schedule.manage returns 403" do
    staff = GymUser.create!(provider: @provider, name: "Staff", phone: "+201099881122",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S", is_owner: false, status: "active")
    do_post(valid_params, token: ProviderApp::AccessToken.sign(staff.id))
    assert_failure :forbidden, "forbidden"
  end

  test "create without token returns 401" do
    do_post(valid_params, token: nil)
    assert_failure :unauthorized, "unauthorized"
  end

  # --- destroy ---
  test "destroy cancels the slot and it drops from index" do
    s = slot
    delete "/provider/slots/#{s.id}", headers: auth_headers, as: :json
    assert_response :ok
    assert_equal "cancelled", s.reload.status

    get "/provider/slots", headers: auth_headers, as: :json
    assert_not_includes data["slots"].map { _1["id"] }, s.id
  end

  test "destroy a slot with booked clients returns 409 and leaves it open" do
    s = slot
    client = Client.create!(phone: "+201088899001", password_hash: "x", full_name: "Booked Client")
    Booking.create!(client: client, slot: s, provider: @provider, subscription_id: SecureRandom.uuid, party_size: 1, status: "booked")
    delete "/provider/slots/#{s.id}", headers: auth_headers, as: :json
    assert_failure :conflict, "slot has booked clients; use cancel session to notify clients"
    assert_equal "open", s.reload.status
  end

  test "destroy a slot whose only booking was cancelled still cancels it" do
    s = slot
    client = Client.create!(phone: "+201088899002", password_hash: "x", full_name: "Gone Client")
    Booking.create!(client: client, slot: s, provider: @provider, subscription_id: SecureRandom.uuid, party_size: 1, status: "cancelled")
    delete "/provider/slots/#{s.id}", headers: auth_headers, as: :json
    assert_response :ok
    assert_equal "cancelled", s.reload.status
  end

  test "destroy when provider status suspended returns 409" do
    s = slot
    @provider.update!(status: "suspended")
    delete "/provider/slots/#{s.id}", headers: auth_headers, as: :json
    assert_failure :conflict, "schedule not editable in current state"
    assert_equal "open", s.reload.status
  end

  test "destroy another provider's slot returns 404" do
    other = Provider.create!(name: "Other", kind: "trainer", status: "incomplete")
    ob = Branch.create!(provider: other, name: "OB", status: "active")
    theirs = SessionSlot.create!(provider: other, branch: ob, kind: "private", starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 1, status: "open")
    delete "/provider/slots/#{theirs.id}", headers: auth_headers, as: :json
    assert_failure :not_found, "not found"
  end

  # --- academy: coach must be assigned to the branch ---
  def academy_setup
    @acad = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved", sports: %w[swimming])
    @main = Branch.create!(provider: @acad, name: "Main", status: "active")
    @zayed = Branch.create!(provider: @acad, name: "Zayed", status: "active")
    hash = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S"
    owner = GymUser.create!(provider: @acad, name: "Owner", phone: "+201012370099", password_hash: hash,
                            is_owner: true, coaches: true, status: "active")
    @sara = GymUser.create!(provider: @acad, name: "Sara", phone: "+201012370001", password_hash: hash,
                            coaches: true, status: "active")
    @sara.coach_branches.create!(branch_id: @main.id)
    owner.coach_branches.create!(branch_id: @main.id)
    @acad_token = ProviderApp::AccessToken.sign(owner.id)
  end

  def acad_post(**overrides)
    post "/provider/slots", params: valid_params(**overrides),
         headers: { "Authorization" => "Bearer #{@acad_token}" }, as: :json
  end

  test "one-off slot for Sara at Zayed is 409" do
    academy_setup
    acad_post(branchId: @zayed.id, coachId: @sara.id)
    assert_failure :conflict, "coach not at this branch"
  end

  test "one-off slot for Sara at Main is 201" do
    academy_setup
    acad_post(branchId: @main.id, coachId: @sara.id)
    assert_response :created
  end

  test "create forces a locked provider audience" do
    @provider.update!(audience: "kids")
    do_post(valid_params(audience: "mixed"))
    assert_response :created
    assert_equal "kids", SessionSlot.find(data["slot"]["id"]).audience
  end

  test "create with a branch of another provider returns 404 branch not found" do
    other = Provider.create!(name: "Other Slots", kind: "trainer", status: "incomplete")
    ob = Branch.create!(provider: other, name: "OB", status: "active")
    do_post(valid_params(branchId: ob.id))
    assert_failure :not_found, "branch not found"
  end
end
