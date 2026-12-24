require "test_helper"

class ProviderApp::PackagesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "incomplete")
    @branch   = Branch.create!(provider: @provider, name: "Test Trainer Branch", status: "active")
    @gym_user = GymUser.create!(
      provider: @provider, name: "Trainer Owner", phone: "+201099887733",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S",
      is_owner: true, status: "active"
    )
    give_sports(@provider, "padel")
    @token = ProviderApp::AccessToken.sign(@gym_user.id)
  end

  def auth_headers = { "Authorization" => "Bearer #{@token}" }
  def data = response.parsed_body["data"]

  def assert_failure(status, message)
    assert_response status
    assert_equal({ "success" => false, "error" => message }, response.parsed_body)
  end

  def do_post(params, token: :default)
    tok     = token == :default ? @token : token
    headers = tok ? { "Authorization" => "Bearer #{tok}" } : {}
    post "/provider/packages", params: params, headers: headers, as: :json
  end

  def do_patch(id, params, token: :default)
    tok     = token == :default ? @token : token
    headers = tok ? { "Authorization" => "Bearer #{tok}" } : {}
    patch "/provider/packages/#{id}", params: params, headers: headers, as: :json
  end

  def do_delete(id, token: :default)
    tok     = token == :default ? @token : token
    headers = tok ? { "Authorization" => "Bearer #{tok}" } : {}
    delete "/provider/packages/#{id}", headers: headers, as: :json
  end

  # --- POST create ---

  test "POST create a private session package returns 201 with correct fields" do
    do_post({
      name: "Personal Training",
      durationDays: 30,
      pricePiastres: 50_000,
      sessionCount: 8,
      bookingType: "private",
      partySize: 1
    })

    assert_response :created
    pkg = data["package"]
    assert_equal "Personal Training", pkg["name"]
    assert_equal 30,                  pkg["durationDays"]
    assert_equal 50_000,              pkg["pricePiastres"]
    assert_equal 8,                   pkg["sessionCount"]
    assert_equal "private",           pkg["bookingType"]
    assert_equal 1,                   pkg["partySize"]
    assert_equal false,               pkg["archived"]
    assert pkg["id"].present?
  end

  test "the sport comes and goes as its key and is saved as its id; an unknown key is a 400" do
    @provider.sport_ids = [ sport_id("padel") ]
    package = { name: "Padel 8", durationDays: 30, pricePiastres: 50_000, sessionCount: 8, bookingType: "group" }
    do_post(package.merge(sport: "padel"))
    assert_response :created
    assert_equal "padel", data["package"]["sport"]
    assert_equal sport_id("padel"), ProviderPackage.find(data["package"]["id"]).sport_id
    get "/provider/packages", headers: auth_headers, as: :json
    assert_equal [ "padel" ], data["packages"].map { _1["sport"] }
    do_post(package.merge(sport: "chess"))
    assert_failure :bad_request, "validation failed"
  end

  test "GET index reads each package's sport with the packages, for 1 package or 5" do
    @provider.sport_ids = [ sport_id("padel") ]
    make = ->(i) { ProviderPackage.create!(provider: @provider, name: "P#{i}", duration_days: 30, price_piastres: 10_000, sport_id: sport_id("padel")) }
    make.(0)
    count = -> { trips_to("sports") { get "/provider/packages", headers: auth_headers, as: :json } }
    one = count.call
    (1..4).each { make.(_1) }
    assert_equal one, count.call
    assert_equal [ "padel" ] * 5, data["packages"].map { _1["sport"] }
  end

  def trips_to(table, &block)
    sent = 0
    counter = ->(*, payload) { sent += 1 if payload[:sql].include?("FROM \"#{table}\"") }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
    sent
  end

  test "POST create a group package returns 201 with partySize null" do
    do_post({
      name: "Group Training",
      durationDays: 14,
      pricePiastres: 20_000,
      sessionCount: 4,
      bookingType: "group"
    })

    assert_response :created
    pkg = data["package"]
    assert_equal "group", pkg["bookingType"]
    assert_nil             pkg["partySize"]
  end

  test "POST with bookingType group and partySize present returns 400 validation failed" do
    do_post({
      name: "Group Training",
      durationDays: 14,
      pricePiastres: 20_000,
      sessionCount: 4,
      bookingType: "group",
      partySize: 2
    })

    assert_failure :bad_request, "validation failed"
  end

  test "POST without token returns 401" do
    do_post({ name: "Test", durationDays: 30, pricePiastres: 10_000, sessionCount: 4, bookingType: "private", partySize: 1 }, token: nil)

    assert_failure :unauthorized, "unauthorized"
  end

  test "POST with missing name returns 400" do
    do_post({ durationDays: 30, pricePiastres: 10_000, sessionCount: 4, bookingType: "private", partySize: 1 })

    assert_failure :bad_request, "validation failed"
  end

  test "POST with invalid bookingType returns 400" do
    do_post({ name: "Test", durationDays: 30, pricePiastres: 10_000, sessionCount: 4, bookingType: "weekly", partySize: 1 })

    assert_failure :bad_request, "validation failed"
  end

  test "POST with durationDays 0 returns 400" do
    do_post({ name: "Test", durationDays: 0, pricePiastres: 10_000, sessionCount: 4, bookingType: "private", partySize: 1 })

    assert_failure :bad_request, "validation failed"
  end

  test "POST with durationDays 3661 returns 400" do
    do_post({ name: "Test", durationDays: 3661, pricePiastres: 10_000, sessionCount: 4, bookingType: "private", partySize: 1 })

    assert_failure :bad_request, "validation failed"
  end

  test "POST with pricePiastres 0 returns 400" do
    do_post({ name: "Test", durationDays: 30, pricePiastres: 0, sessionCount: 4, bookingType: "private", partySize: 1 })

    assert_failure :bad_request, "validation failed"
  end

  test "POST gym provider creates package with null session fields" do
    gym_provider = Provider.create!(name: "Gym", kind: "gym", status: "incomplete")
    Branch.create!(provider: gym_provider, name: "Gym Branch", status: "active")
    gym_user = GymUser.create!(
      provider: gym_provider, name: "Gym Owner", phone: "+201099887722",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S",
      is_owner: true, status: "active"
    )
    gym_token = ProviderApp::AccessToken.sign(gym_user.id)

    post "/provider/packages",
      params: { name: "Monthly", durationDays: 30, pricePiastres: 10_000 },
      headers: { "Authorization" => "Bearer #{gym_token}" },
      as: :json

    assert_response :created
    pkg = data["package"]
    assert_nil pkg["sessionCount"]
    assert_nil pkg["bookingType"]
    assert_nil pkg["partySize"]
  end

  # --- GET index ---

  test "GET index returns active packages only" do
    pkg1 = ProviderPackage.create!(provider: @provider, name: "Active Pkg", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1, sport_id: sport_id("padel"))
    pkg2 = ProviderPackage.create!(provider: @provider, name: "Archived Pkg", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1, archived_at: Time.current, sport_id: sport_id("padel"))

    get "/provider/packages", headers: auth_headers, as: :json

    assert_response :ok
    packages = data["packages"]
    ids = packages.map { _1["id"] }
    assert_includes     ids, pkg1.id
    assert_not_includes ids, pkg2.id
  end

  test "GET index does not return another provider's packages" do
    other_provider = Provider.create!(name: "Other Trainer", kind: "trainer", status: "incomplete")
    Branch.create!(provider: other_provider, name: "Other Branch", status: "active")
    other_pkg = ProviderPackage.create!(provider: other_provider, name: "Other Pkg", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1, sport_id: sport_id("padel"))

    get "/provider/packages", headers: auth_headers, as: :json

    assert_response :ok
    ids = data["packages"].map { _1["id"] }
    assert_not_includes ids, other_pkg.id
  end

  test "GET index without token returns 401" do
    get "/provider/packages", as: :json

    assert_failure :unauthorized, "unauthorized"
  end

  # --- PATCH update ---

  test "PATCH update changes a field and reflects it" do
    pkg = ProviderPackage.create!(provider: @provider, name: "Old Name", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1, sport_id: sport_id("padel"))

    do_patch(pkg.id, { name: "New Name", durationDays: 30, pricePiastres: 10_000, sessionCount: 4, bookingType: "private", partySize: 1 })

    assert_response :ok
    assert_equal "New Name", data["package"]["name"]
    assert_equal "New Name", pkg.reload.name
  end

  test "PATCH another provider's package returns 404" do
    other_provider = Provider.create!(name: "Other Trainer", kind: "trainer", status: "incomplete")
    Branch.create!(provider: other_provider, name: "Other Branch", status: "active")
    other_pkg = ProviderPackage.create!(provider: other_provider, name: "Other Pkg", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1, sport_id: sport_id("padel"))

    do_patch(other_pkg.id, { name: "Hacked", durationDays: 30, pricePiastres: 10_000, sessionCount: 4, bookingType: "private", partySize: 1 })

    assert_failure :not_found, "not found"
  end

  test "PATCH without token returns 401" do
    pkg = ProviderPackage.create!(provider: @provider, name: "Test", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1, sport_id: sport_id("padel"))

    do_patch(pkg.id, { name: "Hacked" }, token: nil)

    assert_failure :unauthorized, "unauthorized"
  end

  # --- DELETE destroy (archive) ---

  test "DELETE archives the package (archived_at set) and disappears from index" do
    pkg = ProviderPackage.create!(provider: @provider, name: "To Archive", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1, sport_id: sport_id("padel"))

    do_delete(pkg.id)

    assert_response :ok
    assert_equal({ "success" => true, "data" => {} }, response.parsed_body)
    assert_not_nil pkg.reload.archived_at

    # Also verify it doesn't appear in GET index
    get "/provider/packages", headers: auth_headers, as: :json
    ids = data["packages"].map { _1["id"] }
    assert_not_includes ids, pkg.id
  end

  test "DELETE another provider's package returns 404" do
    other_provider = Provider.create!(name: "Other Trainer", kind: "trainer", status: "incomplete")
    Branch.create!(provider: other_provider, name: "Other Branch", status: "active")
    other_pkg = ProviderPackage.create!(provider: other_provider, name: "Other Pkg", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1, sport_id: sport_id("padel"))

    do_delete(other_pkg.id)

    assert_failure :not_found, "not found"
  end

  test "DELETE without token returns 401" do
    pkg = ProviderPackage.create!(provider: @provider, name: "Test", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1, sport_id: sport_id("padel"))

    do_delete(pkg.id, token: nil)

    assert_failure :unauthorized, "unauthorized"
  end

  # --- timetable fit ---

  def add_rule(branch, weekday, kind: "group")
    AvailabilityRule.create!(provider: @provider, branch: branch, kind: kind, weekday: weekday,
                             start_time: "10:00", end_time: "11:00",
                             capacity: (kind == "group" ? 5 : nil), published: true, sport_id: sport_id("padel"))
  end

  def fit_body(count: 12, days: 30, type: "group", name: "Fit")
    { name: name, durationDays: days, pricePiastres: 10_000, sessionCount: count, bookingType: type }
  end

  test "POST create that fits no branch returns 422 with the branches and creates nothing" do
    [ 0, 2 ].each { add_rule(@branch, _1) }

    assert_no_difference -> { ProviderPackage.count } do
      do_post(fit_body)
    end

    assert_response :unprocessable_content
    body = response.parsed_body
    assert_equal "package does not fit", body["error"]
    assert_equal 9, body["fit"][0]["maxSessions"]
    assert_equal 16, body["fit"][0]["maxSessionsLongest"]
    assert_equal false, body["fit"][0]["fits"]
  end

  test "POST create that fits at one of two branches returns 201 with a partial fit" do
    other = Branch.create!(provider: @provider, name: "Other", status: "active")
    [ 0, 2, 4 ].each { add_rule(@branch, _1) }
    [ 0, 2 ].each { add_rule(other, _1) }

    do_post(fit_body)

    assert_response :created
    fit = data["package"]["fit"]
    assert_equal "partial", fit["status"]
    assert_equal [ 13, 9 ], fit["branches"].sort_by { -_1["maxSessions"] }.map { _1["maxSessions"] }
    assert_equal [], fit["noTimesBranches"]
  end

  test "POST create with no times of its type saves with no_times and lists the branches" do
    add_rule(@branch, 0, kind: "private")

    do_post(fit_body)

    assert_response :created
    fit = data["package"]["fit"]
    assert_equal "no_times", fit["status"]
    assert_equal [], fit["branches"]
    assert_equal [ { "branchId" => @branch.id, "branchName" => @branch.name } ], fit["noTimesBranches"]
  end

  test "PATCH rename of a package that fits nowhere still returns 200" do
    [ 0, 2 ].each { add_rule(@branch, _1) }
    pkg = ProviderPackage.create!(provider: @provider, name: "Old", duration_days: 30, price_piastres: 10_000,
                                  session_count: 12, booking_type: "group", sport_id: sport_id("padel"))

    do_patch(pkg.id, fit_body.merge(name: "New"))

    assert_response :ok
    assert_equal "New", pkg.reload.name
    assert_equal "none", data["package"]["fit"]["status"]
  end

  test "PATCH changing sessions to a count that still does not fit returns 422" do
    [ 0, 2 ].each { add_rule(@branch, _1) }
    pkg = ProviderPackage.create!(provider: @provider, name: "Old", duration_days: 30, price_piastres: 10_000,
                                  session_count: 12, booking_type: "group", sport_id: sport_id("padel"))

    do_patch(pkg.id, fit_body(count: 10))

    assert_response :unprocessable_content
    assert_equal 12, pkg.reload.session_count
  end

  test "POST gym package returns fit null" do
    gym = Provider.create!(name: "Gym2", kind: "gym", status: "incomplete")
    Branch.create!(provider: gym, name: "Gym2 Branch", status: "active")
    user = GymUser.create!(provider: gym, name: "Gym Owner", phone: "+201099887711",
                           password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S",
                           is_owner: true, status: "active")

    post "/provider/packages", params: { name: "Monthly", durationDays: 30, pricePiastres: 10_000 },
         headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(user.id)}" }, as: :json

    assert_response :created
    assert_nil data["package"]["fit"]
    assert response.parsed_body["data"]["package"].key?("fit")
  end

  def table_queries(&block)
    counts = Hash.new(0)
    counter = lambda do |*, payload|
      payload[:sql].scan(/FROM "(availability_rules|branches|providers)"/) { counts[$1] += 1 }
    end
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
    counts
  end

  test "GET index makes the same rules, branches and providers queries for 1 package or 5" do
    [ 0, 2, 4 ].each { add_rule(@branch, _1) }
    make = ->(i) do
      ProviderPackage.create!(provider: @provider, name: "P#{i}", duration_days: 30 + i, price_piastres: 10_000,
                              session_count: 12 + i, booking_type: i.even? ? "group" : "private", party_size: (1 unless i.even?),
                              sport_id: sport_id("padel"))
    end
    make.(0)
    one = table_queries { get "/provider/packages", headers: auth_headers, as: :json }
    assert_response :ok
    assert_equal 1, one["availability_rules"]

    (1..4).each { make.(_1) }
    five = table_queries { get "/provider/packages", headers: auth_headers, as: :json }
    assert_response :ok
    assert_equal 5, data["packages"].size
    assert_equal one, five
  end

  test "GET index returns fit for each package" do
    [ 0, 2, 4 ].each { add_rule(@branch, _1) }
    3.times do |i|
      ProviderPackage.create!(provider: @provider, name: "P#{i}", duration_days: 30, price_piastres: 10_000,
                              session_count: 12 + i * 2, booking_type: "group", sport_id: sport_id("padel"))
    end

    get "/provider/packages", headers: auth_headers, as: :json

    assert_response :ok
    assert_equal %w[ok none none], data["packages"].map { _1["fit"]["status"] }
  end
end
