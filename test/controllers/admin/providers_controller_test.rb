require "test_helper"

class Admin::ProvidersControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
  end

  def sign_in
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  @@seq = 0
  def make_provider(name, status, phone: nil)
    @@seq += 1
    phone ||= format("+20155%07d", @@seq)
    provider = Provider.create!(name: name, status: status, profile_submitted_at: Time.current)
    GymUser.create!(provider: provider, name: name, phone: phone,
                    password_hash: "h", is_owner: true)
    provider
  end

  test "the admin area requires login" do
    get admin_providers_path
    assert_redirected_to admin_login_path
  end

  test "index filters by status" do
    sign_in
    pending = make_provider("Pending Gym", "pending_review")
    approved = make_provider("Approved Gym", "approved")

    get admin_providers_path(status: "pending_review")
    assert_response :ok
    assert_includes response.body, "Pending Gym"
    assert_not_includes response.body, "Approved Gym"
  end

  test "index searches by name" do
    sign_in
    make_provider("Golden Fitness", "approved")
    make_provider("Silver Club", "approved")

    get admin_providers_path(q: "Golden")
    assert_response :ok
    assert_includes response.body, "Golden Fitness"
    assert_not_includes response.body, "Silver Club"
  end

  test "index searches by owner phone" do
    sign_in
    make_provider("Golden Fitness", "approved", phone: "+201001112233")
    make_provider("Silver Club", "approved", phone: "+209998887766")

    get admin_providers_path(q: "+201001112233")
    assert_response :ok
    assert_includes response.body, "Golden Fitness"
    assert_not_includes response.body, "Silver Club"
  end

  test "show renders a provider" do
    sign_in
    provider = make_provider("Golden Fitness", "pending_review")

    get admin_provider_path(provider)
    assert_response :ok
    assert_includes response.body, "Golden Fitness"
  end

  test "approve sets commission and redirects" do
    sign_in
    provider = make_provider("Golden Fitness", "pending_review")

    post admin_approve_provider_path(provider), params: { commission: "20" }
    assert_redirected_to admin_provider_path(provider)
    provider.reload
    assert_equal "approved", provider.status
    assert_equal 20.0, provider.commission_percent.to_f
  end

  test "approve on an already-approved provider shows an alert and does not change it" do
    sign_in
    provider = make_provider("Golden Fitness", "approved")

    post admin_approve_provider_path(provider), params: { commission: "20" }
    follow_redirect!
    assert_equal "approved", provider.reload.status
    assert_nil provider.commission_percent
  end

  test "show lists all branches for a gym with multiple branches" do
    sign_in
    provider = make_provider("Multi Branch Gym", "pending_review")
    Branch.create!(provider: provider, name: "Downtown Branch", status: "active",
                   gender_policy: "mixed", working_hours: "8am-10pm",
                   latitude: 30.0, longitude: 31.0)
    Branch.create!(provider: provider, name: "Uptown Branch", status: "active",
                   gender_policy: "ladies_only", working_hours: "9am-9pm",
                   latitude: 30.1, longitude: 31.1)

    get admin_provider_path(provider)
    assert_response :ok
    assert_includes response.body, "Downtown Branch"
    assert_includes response.body, "Uptown Branch"
  end

  test "show lists staff users and roles" do
    sign_in
    provider = make_provider("Power Gym", "approved")
    branch = Branch.create!(provider: provider, name: "Main Branch", status: "active",
                            gender_policy: "mixed", working_hours: "7am-11pm",
                            latitude: 30.0, longitude: 31.0)
    staff = GymUser.create!(provider: provider, name: "Ali Hassan", phone: "+20100999001",
                            password_hash: "h", is_owner: false, status: "active")
    role = Role.create!(provider: provider, name: "Staff", is_system: true,
                        permissions: [ "members.view", "reviews.reply" ])
    UserBranchRole.create!(gym_user: staff, role: role, branch: branch)

    get admin_provider_path(provider)
    assert_response :ok
    assert_includes response.body, "Ali Hassan"
    assert_includes response.body, "+20100999001"
    assert_includes response.body, "Staff"
    assert_includes response.body, "Main Branch"
  end
end
