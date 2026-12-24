require "test_helper"

class ProviderApp::SlotsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @provider = give_sports(Provider.create!(name: "Test Trainer", kind: "trainer", status: "incomplete"), "swimming")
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
      starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 1, status: "open", sport_id: sport_id("swimming") }.merge(attrs))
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
    theirs = SessionSlot.create!(provider: other, branch: ob, kind: "private", starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 1, status: "open", sport_id: sport_id("swimming"))

    get "/provider/slots", headers: auth_headers, as: :json

    assert_response :ok
    ids = data["slots"].map { _1["id"] }
    assert_includes ids, open_future.id
    assert_not_includes ids, cancelled.id
    assert_not_includes ids, past.id
    assert_not_includes ids, theirs.id
  end

  test "a session's sport comes and goes as its key, is saved as its id; an unknown key is a 400" do
    @provider.sport_ids = [ sport_id("padel") ]
    do_post(valid_params(sport: "padel"))
    assert_response :created
    assert_equal "padel", data["slot"]["sport"]
    assert_equal sport_id("padel"), SessionSlot.find(data["slot"]["id"]).sport_id
    get "/provider/slots", headers: auth_headers, as: :json
    assert_equal [ "padel" ], data["slots"].map { _1["sport"] }
    do_post(valid_params(sport: "chess"))
    assert_failure :bad_request, "validation failed"
    get "/provider/slots/preview?kind=group&sport=chess", headers: auth_headers, as: :json
    assert_failure :bad_request, "validation failed"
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
    day = (Time.current + 10.days).in_time_zone("Africa/Cairo").to_date
    zone = ActiveSupport::TimeZone["Africa/Cairo"]
    do_post(valid_params(startsAt: "#{day}T18:00", endsAt: "#{day}T19:00"))
    assert_response :created
    assert_equal zone.local(day.year, day.month, day.day, 18).utc, SessionSlot.find(data["slot"]["id"]).starts_at

    do_post(valid_params(startsAt: "#{day}T18:00:00Z", endsAt: "#{day}T19:00:00Z"))
    assert_response :created
    assert_equal Time.utc(day.year, day.month, day.day, 18, 0), SessionSlot.find(data["slot"]["id"]).starts_at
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
    theirs = SessionSlot.create!(provider: other, branch: ob, kind: "private", starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 1, status: "open", sport_id: sport_id("swimming"))
    delete "/provider/slots/#{theirs.id}", headers: auth_headers, as: :json
    assert_failure :not_found, "not found"
  end

  # --- academy: coach must be assigned to the branch ---
  def academy_setup
    @acad = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved")
    @acad.sport_ids = [ sport_id("swimming") ]
    @main = Branch.create!(provider: @acad, name: "Main", status: "active")
    @zayed = Branch.create!(provider: @acad, name: "Zayed", status: "active")
    hash = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S"
    owner = GymUser.create!(provider: @acad, name: "Owner", phone: "+201012370099", password_hash: hash,
                            is_owner: true, coaches: true, status: "active")
    @sara = GymUser.create!(provider: @acad, name: "Sara", phone: "+201012370001", password_hash: hash,
                            coaches: true, status: "active")
    [ owner, @sara ].each { _1.sport_ids = [ sport_id("swimming") ] }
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

  # --- academy coach adds their own sessions; tell clients ---
  def coach_setup
    academy_setup
    @sara_token = ProviderApp::AccessToken.sign(@sara.id)
  end

  def sara_post(**overrides)
    post "/provider/slots", params: valid_params(**overrides), headers: { "Authorization" => "Bearer #{@sara_token}" }, as: :json
  end

  test "academy coach creates a session for themself at an assigned branch" do
    coach_setup
    sara_post(branchId: @main.id)
    assert_response :created
    assert_equal @sara.id, SessionSlot.find(data["slot"]["id"]).coach_id
    assert_equal 0, data["notified"]
    assert_nil data["bookedClientId"]
  end

  test "academy coach's coachId for another coach is ignored and forced to self" do
    coach_setup
    owner = @acad.gym_users.find_by(is_owner: true)
    sara_post(branchId: @main.id, coachId: owner.id)
    assert_response :created
    assert_equal @sara.id, SessionSlot.find(data["slot"]["id"]).coach_id
  end

  test "academy coach at an unassigned branch gets 403" do
    coach_setup
    sara_post(branchId: @zayed.id)
    assert_failure :forbidden, "forbidden"
  end

  test "academy coach still cannot destroy" do
    coach_setup
    sara_post(branchId: @main.id)
    delete "/provider/slots/#{data['slot']['id']}", headers: { "Authorization" => "Bearer #{@sara_token}" }, as: :json
    assert_failure :forbidden, "forbidden"
  end

  def private_package_sub(provider, client, used: 0)
    pkg = ProviderPackage.create!(provider: provider, name: "p", duration_days: 30, price_piastres: 80_000, session_count: 8, booking_type: "private",
                                 sport_id: sport_id("swimming"))
    Subscription.create!(client: client, coach: nil, partner_type: "training", provider_id: provider.id, provider_package_id: pkg.id,
                         status: "active", price_piastres: 80_000, commission_percent: 10, commission_piastres: 8_000,
                         starts_at: 10.days.ago, ends_at: 30.days.from_now, sessions_total: 8, sessions_used: used,
                         sport_id: sport_id("swimming"))
  end

  def make_client(name)
    Client.create!(phone: "+2010666#{rand(10_000..99_999)}", password_hash: "x", full_name: name)
  end

  test "owner gets preview counts" do
    a = make_client("A")
    private_package_sub(@provider, a)
    get "/provider/slots/preview", params: { kind: "private", audience: "mixed" }, headers: auth_headers
    assert_response :ok
    assert_equal({ "total" => 1, "package" => 1, "single" => 0 }, data)
  end

  test "an academy coach CoachNa rejected is told nobody will hear, and has no client to pick" do
    coach_setup
    private_package_sub(@acad, make_client("A"))
    headers = { "Authorization" => "Bearer #{@sara_token}" }
    @sara.update!(approval_status: "rejected") # A3: a waiting coach takes clients; only a rejected one doesn't
    get "/provider/slots/preview", params: { kind: "private", audience: "mixed" }, headers: headers
    assert_equal({ "total" => 0, "package" => 0, "single" => 0, "hidden" => true }, data)
    get "/provider/slots/private_clients", params: { audience: "mixed" }, headers: headers
    assert_empty data["clients"]
  end

  test "preview with a bad kind returns 400" do
    get "/provider/slots/preview", params: { kind: "x" }, headers: auth_headers
    assert_response :bad_request
  end

  test "private_clients lists eligible clients" do
    a = make_client("Alia")
    private_package_sub(@provider, a, used: 3)
    make_client("Nobody")
    get "/provider/slots/private_clients", params: { audience: "mixed" }, headers: auth_headers
    assert_response :ok
    assert_equal [ { "id" => a.id, "name" => "Alia", "sessionsLeft" => 5 } ], data["clients"]
  end

  test "create with clientId books the client and reports it" do
    a = make_client("Alia")
    private_package_sub(@provider, a)
    do_post(valid_params(clientId: a.id))
    assert_response :created
    assert_equal a.id, data["bookedClientId"]
    assert_equal 1, data["notified"]
    assert_equal 1, data["slot"]["bookedCount"]
  end

  test "create with clientId for an ineligible client returns 409" do
    a = make_client("Alia")
    do_post(valid_params(clientId: a.id))
    assert_failure :conflict, "client cannot be booked"
  end

  test "overlapping coach-less gym classes are both created" do
    gym = Provider.create!(name: "Iron Gym", kind: "gym", status: "approved")
    gb = Branch.create!(provider: gym, name: "Main", status: "active")
    owner = GymUser.create!(provider: gym, name: "Gym Owner", phone: "+201012370056", is_owner: true, status: "active",
                            password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S")
    headers = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(owner.id)}" }
    2.times do
      post "/provider/slots", params: valid_params(branchId: gb.id, kind: "group", capacity: 20), headers: headers, as: :json
      assert_response :created
    end
    assert_equal 2, gym.session_slots.count
  end

  test "destroy a slot a client is paying for returns 409 and leaves it open; a gym still can" do
    s = slot(booked_count: 1)
    client = make_client("Paying Client")
    Booking.create!(client: client, slot: s, provider: @provider, subscription_id: SecureRandom.uuid, party_size: 1, status: "pending_payment",
                    hold_expires_at: 10.minutes.from_now)
    delete "/provider/slots/#{s.id}", headers: auth_headers, as: :json
    assert_failure :conflict, "slot has booked clients; use cancel session to notify clients"
    assert_equal "open", s.reload.status

    @provider.update!(kind: "gym")
    delete "/provider/slots/#{s.id}", headers: auth_headers, as: :json
    assert_response :ok
  end

  test "index leaves out a closed session nobody is left in, and marks one with clients" do
    gone = slot(closed_at: Time.current)
    kept = slot(closed_at: Time.current, booked_count: 1)
    get "/provider/slots", headers: auth_headers, as: :json
    ids = data["slots"].to_h { [ _1["id"], _1["closed"] ] }
    assert_equal({ kept.id => true }, ids.slice(gone.id, kept.id))
  end

  test "private_clients for a date leaves out a package that ends before it" do
    a = make_client("Alia")
    private_package_sub(@provider, a) # ends in 30 days
    get "/provider/slots/private_clients", params: { audience: "mixed", startsAt: 29.days.from_now.iso8601 }, headers: auth_headers
    assert_equal [ a.id ], data["clients"].map { _1["id"] }
    get "/provider/slots/private_clients", params: { audience: "mixed", startsAt: 31.days.from_now.iso8601 }, headers: auth_headers
    assert_equal [], data["clients"]
  end
end
