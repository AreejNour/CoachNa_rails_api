require "test_helper"

# The provider page in tabs (owner decisions 2026-12-24, docs/superpowers/plans/2026-12-24-admin-provider-tabs-data.md):
# each tab has its own address and shows only its part; the header carries this month's money, bookings and the rating.
class Admin::ProviderTabsTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "tabs@coachna.app", name: "Tabs", password: "Secret123")
    post "/admin/login", params: { email: "tabs@coachna.app", password: "Secret123" }
    @academy = create_provider("Nile Swim", kind: "academy")
  end

  @@seq = 0
  def create_provider(name, kind: "trainer")
    @@seq += 1
    Admin::ProviderCreation.call(admin: @admin, params: {
      kind: kind, name: name, phone: format("11%08d", @@seq), country: "EG", sports: [ "padel" ], owner_sports: [ "padel" ],
      owner_name: "Owner #{@@seq}",
      branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }, commission: "15"
    })
  end

  def queries
    count = 0
    sub = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, p| count += 1 unless p[:name].in?(%w[SCHEMA TRANSACTION]) }
    yield
    count
  ensure
    ActiveSupport::Notifications.unsubscribe(sub)
  end

  test "every tab opens on its own address and is marked in the tab bar" do
    { nil => "Overview", "branches" => "Branches", "coaches" => "Coaches", "packages" => "Packages",
      "photos" => "Photos", "documents" => "Documents", "settings" => "Settings" }.each do |tab, label|
      get(tab ? admin_provider_tab_path(@academy, tab) : admin_provider_path(@academy))
      assert_response :ok, label
      assert_select "nav.prov-tabs a.on[aria-current=page]", label
    end
  end

  test "each tab shows only its own part" do
    get admin_provider_path(@academy)
    assert_select "h2", text: /Profile/
    assert_select "h2", text: /Branches/, count: 0
    assert_select "h2", text: /Packages/, count: 0

    get admin_provider_tab_path(@academy, "branches")
    assert_select ".branch-table"
    assert_select "h2", text: /Profile/, count: 0

    get admin_provider_tab_path(@academy, "settings")
    assert_select "h3", text: /Who is this for/
    assert_select "h2", text: /Profile/, count: 0

    get admin_provider_tab_path(@academy, "documents")
    assert_select "h2", text: /Documents/
  end

  test "a private coach has no Coaches tab" do
    coach = create_provider("Nour Hassan")
    get admin_provider_path(coach)
    assert_select "nav.prov-tabs a", text: "Coaches", count: 0
  end

  test "the branches table sends the same number of queries for one branch and for five" do
    get admin_provider_tab_path(@academy, "branches")
    one = queries { get admin_provider_tab_path(@academy, "branches") }
    4.times { |i| @academy.branches.create!(name: "B#{i}", status: "active", governorate: "cairo", area: "maadi") }
    five = queries { get admin_provider_tab_path(@academy, "branches") }
    assert_equal one, five
    assert_select ".branch-table tbody tr", 5
  end

  test "hiding a branch comes back to the Branches tab" do
    second = @academy.branches.create!(name: "Maadi", status: "active", governorate: "cairo", area: "maadi")
    post hide_admin_provider_branch_path(@academy, second)
    assert_redirected_to admin_provider_tab_path(@academy, "branches")
  end

  test "saving a setting comes back to the Settings tab" do
    patch admin_provider_single_prices_path(@academy), params: { single_group_egp: "300", single_private_egp: "" }
    assert_redirected_to admin_provider_tab_path(@academy, "settings")
  end

  test "the header shows this month's money, bookings and the rating" do
    client = Client.create!(full_name: "Payer", phone: "+201588800001", password_hash: "h")
    sub = Subscription.create!(client: client, partner_type: "training", provider_id: @academy.id, status: "active", price_piastres: 40_000,
                               commission_percent: 10, commission_piastres: 4_000, starts_at: Time.current, ends_at: 30.days.from_now)
    Payment.create!(client_id: client.id, purpose: "subscription", subscription_id: sub.id, amount_piastres: 40_000,
                    provider: "paymob", status: "paid", paid_at: Time.current)
    TrainingReview.create!(client: client, provider: @academy, rating: 4, status: "visible")
    TrainingReview.create!(client: Client.create!(full_name: "Two", phone: "+201588800002", password_hash: "h"),
                           provider: @academy, rating: 5, status: "visible")

    get admin_provider_path(@academy)
    assert_select ".prov-nums .prov-num", /This month.*EGP 400\.00/m
    assert_select ".prov-nums .prov-num", /Bookings.*1/m
    assert_select ".prov-nums .prov-num", /Rating.*4\.5.*2 reviews/m
  end

  test "the Settings tab has one Save changes bar for its parts, each still sent to its own save" do
    get admin_provider_tab_path(@academy, "settings")
    assert_select "form.settings-part", 6
    assert_select "form.settings-part[data-part='Who it is for'][action=?]", admin_provider_audience_path(@academy)
    assert_select "form.settings-part[action=?]", admin_provider_cancel_rules_path(@academy)
    assert_select "form.settings-part .part-save", 6
    assert_select "#save-bar[hidden] button#save-all", "Save changes"
    assert_select "#save-bar button#save-undo", "Undo"
  end

  test "a branch has its own page with its photos, weekly times and next sessions" do
    branch = @academy.branches.sole
    get admin_provider_tab_path(@academy, "branches")
    assert_select ".branch-table a[href=?]", admin_provider_branch_path(@academy, branch)
    get admin_provider_branch_path(@academy, branch)
    assert_response :ok
    assert_select "nav.prov-tabs a.on", "Branches"
    assert_select ".branch-hero h2", branch.name
    assert_select "h2", text: /Photos/
    assert_select "h2", text: /Weekly times here/
    assert_select "h2", text: /Next sessions here/
    assert_select "a[href=?]", edit_admin_provider_branch_path(@academy, branch), text: /Edit branch/
  end

  test "another place's branch is not found under this place" do
    other = create_provider("Other", kind: "academy")
    get admin_provider_branch_path(@academy, other.branches.sole)
    assert_response :not_found
  end
end
