require "test_helper"

# Packages per branch, M4 Task 2: the admin's Settings tab shows and changes "Same for the whole academy / Different for each
# branch" with the coach app's own orchestrator, and in branch mode points the single prices to the Branches tab.
class Admin::PackagesByAdminTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "pkgby@coachna.app", name: "Team", password: "Secret123")
    post "/admin/login", params: { email: "pkgby@coachna.app", password: "Secret123" }
    @academy = create_provider("Nile Swim", kind: "academy")
  end

  @@seq = 0
  def create_provider(name, kind: "trainer")
    @@seq += 1
    Admin::ProviderCreation.call(admin: @admin, params: {
      kind: kind, name: name, phone: format("15%08d", @@seq), country: "EG", sports: [ "padel" ], owner_sports: [ "padel" ],
      owner_name: "Owner #{@@seq}",
      branches: { "0" => { name: "Zayed", governorate: "giza", area: "sheikh_zayed" } }, commission: "15"
    })
  end

  def second_branch(provider = @academy) = provider.branches.create!(name: "Maadi", status: "active", governorate: "cairo", area: "maadi")

  def settings = get(admin_provider_tab_path(@academy, "settings"))

  test "the Packages part shows only with two active branches" do
    settings
    assert_select "form.settings-part[data-part='Packages']", 0
    hidden = @academy.branches.create!(name: "Old", status: "hidden", governorate: "cairo", area: "maadi")
    settings
    assert_select "form.settings-part[data-part='Packages']", 0

    second_branch
    settings
    assert_select "form.settings-part[data-part='Packages'][action=?]", admin_provider_packages_by_path(@academy) do
      assert_select ".chip-radio input[type=radio][name=packages_by][value=academy][checked]"
      assert_select ".chip-radio input[type=radio][name=packages_by][value=branch]:not([checked])"
      assert_select ".chip-radio span", "Same for the whole academy"
      assert_select ".chip-radio span", "Different for each branch"
      assert_select "small", /One list of packages and prices, shown at every branch\./
      assert_select "small", /Each branch has its own packages and prices\. Clients see only that branch's\./
      assert_select ".part-save button[type=submit]"
    end
    assert_select "form.settings-part[data-part='Packages'] select", 0
    assert hidden
  end

  test "saving goes through SavePackagesByOrchestrator and says Saved" do
    second_branch
    called = nil
    original = ProviderApp::SavePackagesByOrchestrator.method(:call)
    swap_method(ProviderApp::SavePackagesByOrchestrator, :call, ->(**kw) { called = kw; original.call(**kw) }) do
      patch admin_provider_packages_by_path(@academy), params: { packages_by: "branch" }
    end
    assert_redirected_to admin_provider_tab_path(@academy, "settings")
    assert_equal "Saved.", flash[:notice]
    assert_equal [ @academy.id, "branch" ], [ called[:provider_id], called[:input].packages_by ]
    assert_equal "branch", @academy.reload.packages_by

    patch admin_provider_packages_by_path(@academy), params: { packages_by: "academy" }
    assert_equal "Saved.", flash[:notice]
    assert_equal "academy", @academy.reload.packages_by
  end

  test "with active packages it says Remove the packages first and nothing changes" do
    second_branch
    @academy.provider_packages.create!(name: "Basic", session_count: 4, booking_type: "group", duration_days: 30,
                                       price_piastres: 25_000, sport_id: sport_id("padel"))
    patch admin_provider_packages_by_path(@academy), params: { packages_by: "branch" }
    assert_redirected_to admin_provider_tab_path(@academy, "settings")
    assert_equal "Remove the packages first.", flash[:alert]
    assert_equal "academy", @academy.reload.packages_by
  end

  test "a bad choice, one branch and a locked provider are refused" do
    patch admin_provider_packages_by_path(@academy), params: { packages_by: "branch" }
    assert_equal "Add a second branch first.", flash[:alert]
    assert_equal "academy", @academy.reload.packages_by

    second_branch
    patch admin_provider_packages_by_path(@academy), params: { packages_by: "nope" }
    assert_equal "Choose one of the two choices.", flash[:alert]
    assert_equal "academy", @academy.reload.packages_by

    @academy.update!(status: "rejected")
    patch admin_provider_packages_by_path(@academy), params: { packages_by: "branch" }
    assert_match(/can't be edited/, flash[:alert])
    assert_equal "academy", @academy.reload.packages_by
  end

  test "a private coach with two branches gets the part too" do
    coach = create_provider("Nour Hassan")
    second_branch(coach)
    get admin_provider_tab_path(coach, "settings")
    assert_select "form.settings-part[data-part='Packages']"
    patch admin_provider_packages_by_path(coach), params: { packages_by: "branch" }
    assert_equal "branch", coach.reload.packages_by
  end

  test "branch mode: Single sessions points to the Branches tab instead of the form" do
    second_branch
    @academy.update_columns(packages_by: "branch")
    settings
    assert_select "form[action=?]", admin_provider_single_prices_path(@academy), 0
    assert_select "p", text: "Prices are set for each branch: see Branches." do
      assert_select "a[href=?]", admin_provider_tab_path(@academy, "branches"), "Branches"
    end
    assert_select "form.settings-part[data-part='Packages'] input[value=branch][checked]"
  end

  test "a branch-mode provider left with one active branch can still go back" do
    @academy.update_columns(packages_by: "branch")
    settings
    assert_select "form.settings-part[data-part='Packages']"
    patch admin_provider_packages_by_path(@academy), params: { packages_by: "academy" }
    assert_equal "academy", @academy.reload.packages_by
  end

  test "academy mode keeps the Single sessions form" do
    second_branch
    settings
    assert_select "form.settings-part[data-part='Single sessions'][action=?]", admin_provider_single_prices_path(@academy)
    assert_select "p", text: "Prices are set for each branch: see Branches.", count: 0
  end
end
