require "test_helper"

# Packages per branch, M4 Task 3: in branch mode each branch has its own single-session prices; the admin sees them on the
# Branches tab and sets them on the branch page through the coach app's SaveBranchSinglePricesOrchestrator.
class Admin::BranchSinglePricesAdminTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "bsp@coachna.app", name: "Team", password: "Secret123")
    post "/admin/login", params: { email: "bsp@coachna.app", password: "Secret123" }
    @academy = create_provider("Nile Swim", kind: "academy")
    @zayed = @academy.branches.sole
    @maadi = @academy.branches.create!(name: "Maadi", status: "active", governorate: "cairo", area: "maadi")
  end

  @@seq = 0
  def create_provider(name, kind: "trainer")
    @@seq += 1
    Admin::ProviderCreation.call(admin: @admin, params: {
      kind: kind, name: name, phone: format("15%08d", 5000 + @@seq), country: "EG", sports: [ "padel" ], owner_sports: [ "padel" ],
      owner_name: "Owner #{@@seq}",
      branches: { "0" => { name: "Zayed", governorate: "giza", area: "sheikh_zayed" } }, commission: "15"
    })
  end

  def branch_mode! = @academy.update_columns(packages_by: "branch")

  def prices(branch) = branch.reload.then { [ _1.single_group_price_piastres, _1.single_private_price_piastres ] }

  test "branch mode: each branch row shows its group and private single prices" do
    branch_mode!
    @zayed.update_columns(single_group_price_piastres: 15_000)
    get admin_provider_tab_path(@academy, "branches")
    assert_select ".branch-table thead th", text: "Single sessions", count: 1
    assert_select ".branch-table tbody tr", 2
    assert_select ".branch-table tbody tr", text: /Zayed/ do
      assert_select "td[data-single-prices]", /Group: EGP 150\.00.*Private: Not offered/m
    end
    assert_select ".branch-table tbody tr", text: /Maadi/ do
      assert_select "td[data-single-prices]", /Group: Not offered.*Private: Not offered/m
    end
  end

  test "academy mode shows no branch prices" do
    @zayed.update_columns(single_group_price_piastres: 15_000)
    get admin_provider_tab_path(@academy, "branches")
    assert_select ".branch-table th", text: "Single sessions", count: 0
    assert_select "td[data-single-prices]", 0
    get admin_provider_branch_path(@academy, @zayed)
    assert_select "form[action=?]", admin_provider_branch_single_prices_path(@academy, @zayed), 0
    assert_select "h2", text: /Single sessions/, count: 0
  end

  test "branch mode: the branch page saves its prices through SaveBranchSinglePricesOrchestrator" do
    branch_mode!
    get admin_provider_branch_path(@academy, @maadi)
    assert_select "form[action=?]", admin_provider_branch_single_prices_path(@academy, @maadi) do
      assert_select "input[name=single_group_egp]"
      assert_select "input[name=single_private_egp]"
    end
    called = nil
    original = ProviderApp::SaveBranchSinglePricesOrchestrator.method(:call)
    swap_method(ProviderApp::SaveBranchSinglePricesOrchestrator, :call, ->(**kw) { called = kw; original.call(**kw) }) do
      patch admin_provider_branch_single_prices_path(@academy, @maadi), params: { single_group_egp: "150", single_private_egp: "400.50" }
    end
    assert_redirected_to admin_provider_branch_path(@academy, @maadi)
    assert_equal "Single-session prices saved.", flash[:notice]
    assert_equal [ @academy.id, @maadi.id ], [ called[:provider_id], called[:input].branch_id ]
    assert_equal [ 15_000, 40_050 ], prices(@maadi)
    assert_equal [ nil, nil ], prices(@zayed)

    patch admin_provider_branch_single_prices_path(@academy, @maadi), params: { single_group_egp: "", single_private_egp: "400.50" }
    assert_equal [ nil, 40_050 ], prices(@maadi)
    get admin_provider_branch_path(@academy, @maadi)
    assert_select "input[name=single_private_egp][value=?]", "400.50"
  end

  test "bad prices are form errors and save nothing" do
    branch_mode!
    @maadi.update_columns(single_group_price_piastres: 15_000)
    patch admin_provider_branch_single_prices_path(@academy, @maadi), params: { single_group_egp: "-3", single_private_egp: "200" }
    assert_response :unprocessable_entity
    assert_select ".flash.alert", /Single group session price must be a positive amount in EGP/
    assert_select "input[name=single_group_egp][value=?]", "-3"
    assert_equal [ 15_000, nil ], prices(@maadi)
  end

  test "the orchestrator's refusal becomes a form error" do
    branch_mode!
    swap_method(ProviderApp::SaveBranchSinglePricesOrchestrator, :call, ->(**) { raise ApiError.new(409, "changed, try again") }) do
      patch admin_provider_branch_single_prices_path(@academy, @maadi), params: { single_group_egp: "150", single_private_egp: "" }
    end
    assert_response :unprocessable_entity
    assert_select ".flash.alert", /The branch changed meanwhile\. Try again\./
    assert_equal [ nil, nil ], prices(@maadi)
  end

  test "another provider's branch and a locked provider are refused" do
    branch_mode!
    other = create_provider("Other Coach")
    patch admin_provider_branch_single_prices_path(@academy, other.branches.sole), params: { single_group_egp: "150", single_private_egp: "" }
    assert_redirected_to admin_provider_tab_path(@academy, "branches")
    assert_equal "Branch not found.", flash[:alert]
    assert_equal [ nil, nil ], prices(other.branches.sole)

    @academy.update!(status: "rejected")
    patch admin_provider_branch_single_prices_path(@academy, @maadi), params: { single_group_egp: "150", single_private_egp: "" }
    assert_match(/can't be edited/, flash[:alert])
    assert_equal [ nil, nil ], prices(@maadi)
  end
end
