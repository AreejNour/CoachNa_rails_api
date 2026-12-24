require "test_helper"

class ProviderApp::ReviewControllerTest < ActionDispatch::IntegrationTest
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "incomplete")
    @branch   = Branch.create!(provider: @provider, name: "Test Trainer Branch", status: "active")
    @gym_user = GymUser.create!(
      provider: @provider, name: "Trainer Owner", phone: "+201099887744",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S",
      is_owner: true, status: "active"
    )
    @token = ProviderApp::AccessToken.sign(@gym_user.id)
  end

  def auth_headers = { "Authorization" => "Bearer #{@token}" }
  def data = response.parsed_body["data"]

  def make_fully_satisfied
    @branch.update!(gender_policy: "mixed", governorate: "cairo", area: "maadi")
    give_sports(@provider, "football")
    ProviderPackage.create!(sport_id: sport_id("football"),
      provider: @provider, name: "Basic", duration_days: 30, price_piastres: 10_000,
      session_count: 8, booking_type: "private", party_size: 1
    )
    %w[id_front id_back certification].each do |kind|
      Document.create!(provider: @provider, kind: kind, file_path: "x")
    end
    # Three weekdays, so the 8-session package fits the timetable.
    [ 0, 2, 4 ].each do |weekday|
      AvailabilityRule.create!(sport_id: sport_id("football"), provider: @provider, branch: @branch, kind: "private", weekday: weekday,
                               start_time: "09:00", end_time: "10:00", published: true)
    end
  end

  def assert_failure(status, message)
    assert_response status
    assert_equal({ "success" => false, "error" => message }, response.parsed_body.slice("success", "error"))
  end

  # --- GET /provider/profile/status ---

  test "GET status on a bare trainer returns 200 with all three missing" do
    get "/provider/profile/status", headers: auth_headers

    assert_response :ok
    assert_equal %w[sports package documents area], data["missing"]
    assert_equal "incomplete", data["status"]
    assert_nil data["rejectionReason"]
  end

  test "what keeps clients from finding them, for the card on Home; not for a gym" do
    get "/provider/profile/status", headers: auth_headers
    assert_equal %w[package schedule], data["goLive"]
    make_fully_satisfied
    get "/provider/profile/status", headers: auth_headers
    assert_equal [], data["goLive"]
    @provider.update!(kind: "gym")
    get "/provider/profile/status", headers: auth_headers
    assert_nil data["goLive"]
  end

  test "GET status returns required fields" do
    get "/provider/profile/status", headers: auth_headers

    assert_response :ok
    assert_includes data.keys, "status"
    assert_includes data.keys, "missing"
    assert_includes data.keys, "rejectionReason"
    assert_includes data.keys, "commissionPercent"
    assert_equal %w[id_front id_back certification], data["details"]["missingDocuments"]
  end

  test "GET status without token returns 401" do
    get "/provider/profile/status"

    assert_response :unauthorized
  end

  test "GET status flags a missing area for a trainer and clears it once set" do
    make_fully_satisfied
    @branch.update!(governorate: nil, area: nil)

    get "/provider/profile/status", headers: auth_headers
    assert_equal %w[area], data["missing"]

    @branch.update!(governorate: "giza", area: "october")
    get "/provider/profile/status", headers: auth_headers
    assert_equal [], data["missing"]
  end

  test "GET status never asks a gym for an area" do
    @provider.update!(kind: "gym")
    @branch.update!(working_hours: { "mon" => ["09:00", "17:00"] })

    get "/provider/profile/status", headers: auth_headers

    assert_not_includes data["missing"], "area"
  end

  # --- POST /provider/profile/submit ---

  test "POST submit with gaps returns 400 with missing list" do
    post "/provider/profile/submit", headers: auth_headers

    assert_response :bad_request
    body = response.parsed_body
    assert_equal false, body["success"]
    assert_equal "missing requirements", body["error"]
    assert_equal %w[sports package documents area], body["missing"]
    assert_equal "incomplete", @provider.reload.status
  end

  test "POST submit when status is not incomplete returns 409" do
    @provider.update!(status: "pending_review")

    post "/provider/profile/submit", headers: auth_headers

    assert_response :conflict
    assert_equal "profile not submittable in current state", response.parsed_body["error"]
    assert_equal "pending_review", @provider.reload.status
  end

  test "POST submit when fully satisfied returns 200 with pending_review status" do
    make_fully_satisfied

    post "/provider/profile/submit", headers: auth_headers

    assert_response :ok
    assert_equal({ "success" => true, "data" => { "status" => "pending_review" } }, response.parsed_body)
    @provider.reload
    assert_equal "pending_review", @provider.status
    assert_not_nil @provider.profile_submitted_at
    assert_nil @provider.rejection_reason
  end

  test "POST submit clears rejection_reason on success" do
    make_fully_satisfied
    @provider.update!(rejection_reason: "old reason")

    post "/provider/profile/submit", headers: auth_headers

    assert_response :ok
    assert_nil @provider.reload.rejection_reason
  end

  test "POST submit without token returns 401" do
    post "/provider/profile/submit"

    assert_response :unauthorized
  end

  test "a suspended provider reads why, in the admin's latest words; nobody else does" do
    @provider.update!(status: "suspended")
    admin = AdminUser.create!(email: "why@coachna.local", name: "Why", password: "Secret12345")
    @provider.provider_status_changes.create!(admin_id: admin.id, from_status: "approved", to_status: "suspended", reason: "Old", created_at: 2.days.ago)
    @provider.provider_status_changes.create!(admin_id: admin.id, from_status: "approved", to_status: "suspended", reason: "Certificate expired")
    get "/provider/profile/status", headers: auth_headers
    assert_equal "Certificate expired", data["statusReason"]
    @provider.update!(status: "approved")
    get "/provider/profile/status", headers: auth_headers
    assert_nil data["statusReason"]
  end
end
