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
    pkg1 = ProviderPackage.create!(provider: @provider, name: "Active Pkg", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1)
    pkg2 = ProviderPackage.create!(provider: @provider, name: "Archived Pkg", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1, archived_at: Time.current)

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
    other_pkg = ProviderPackage.create!(provider: other_provider, name: "Other Pkg", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1)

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
    pkg = ProviderPackage.create!(provider: @provider, name: "Old Name", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1)

    do_patch(pkg.id, { name: "New Name", durationDays: 30, pricePiastres: 10_000, sessionCount: 4, bookingType: "private", partySize: 1 })

    assert_response :ok
    assert_equal "New Name", data["package"]["name"]
    assert_equal "New Name", pkg.reload.name
  end

  test "PATCH another provider's package returns 404" do
    other_provider = Provider.create!(name: "Other Trainer", kind: "trainer", status: "incomplete")
    Branch.create!(provider: other_provider, name: "Other Branch", status: "active")
    other_pkg = ProviderPackage.create!(provider: other_provider, name: "Other Pkg", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1)

    do_patch(other_pkg.id, { name: "Hacked", durationDays: 30, pricePiastres: 10_000, sessionCount: 4, bookingType: "private", partySize: 1 })

    assert_failure :not_found, "not found"
  end

  test "PATCH without token returns 401" do
    pkg = ProviderPackage.create!(provider: @provider, name: "Test", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1)

    do_patch(pkg.id, { name: "Hacked" }, token: nil)

    assert_failure :unauthorized, "unauthorized"
  end

  # --- DELETE destroy (archive) ---

  test "DELETE archives the package (archived_at set) and disappears from index" do
    pkg = ProviderPackage.create!(provider: @provider, name: "To Archive", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1)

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
    other_pkg = ProviderPackage.create!(provider: other_provider, name: "Other Pkg", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1)

    do_delete(other_pkg.id)

    assert_failure :not_found, "not found"
  end

  test "DELETE without token returns 401" do
    pkg = ProviderPackage.create!(provider: @provider, name: "Test", duration_days: 30, price_piastres: 10_000, session_count: 4, booking_type: "private", party_size: 1)

    do_delete(pkg.id, token: nil)

    assert_failure :unauthorized, "unauthorized"
  end
end
