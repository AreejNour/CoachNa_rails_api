require "test_helper"

# Packages per branch, Task 4: PATCH /provider/branches/:id/single-prices { groupPiastres?, privatePiastres? } — a branch's
# own single-session prices (used when the provider's packages are per branch).
class ProviderApp::BranchSinglePricesControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  def sign_in_as(owner: true, kind: "academy")
    @provider = give_sports(Provider.create!(name: "Acad", kind: kind, status: "approved"), "swimming")
    @branch = Branch.create!(provider: @provider, name: "Maadi", status: "active")
    @user = GymUser.create!(provider: @provider, name: "U", phone: "+201099771166", password_hash: HASH, is_owner: owner, status: "active")
    @token = ProviderApp::AccessToken.sign(@user.id)
  end

  def save(body, branch: @branch)
    patch "/provider/branches/#{branch.id}/single-prices", params: body, headers: { "Authorization" => "Bearer #{@token}" }, as: :json
  end

  def prices = response.parsed_body["data"]["branch"]["singlePrices"]

  test "the owner sets both prices on a branch" do
    sign_in_as
    save({ groupPiastres: 15_000, privatePiastres: 35_000 })
    assert_response :ok
    assert_equal({ "groupPiastres" => 15_000, "privatePiastres" => 35_000 }, prices)
    assert_equal [ 15_000, 35_000 ], @branch.reload.then { [ _1.single_group_price_piastres, _1.single_private_price_piastres ] }
  end

  test "one key changes only that price, null clears it" do
    sign_in_as
    @branch.update!(single_group_price_piastres: 15_000, single_private_price_piastres: 35_000)
    save({ privatePiastres: nil })
    assert_response :ok
    assert_equal({ "groupPiastres" => 15_000, "privatePiastres" => nil }, prices)
  end

  test "works for a private coach and in either mode" do
    sign_in_as(kind: "trainer")
    save({ groupPiastres: 20_000 })
    assert_response :ok
    @provider.update!(packages_by: "branch")
    save({ groupPiastres: 25_000 })
    assert_response :ok
    assert_equal 25_000, @branch.reload.single_group_price_piastres
  end

  test "another provider's branch is not found" do
    sign_in_as
    theirs = Branch.create!(provider: Provider.create!(name: "Other", kind: "academy", status: "approved"), name: "X", status: "active")
    save({ groupPiastres: 15_000 }, branch: theirs)
    assert_response :not_found
    assert_nil theirs.reload.single_group_price_piastres
  end

  test "no price key, zero, a fraction or too much is 400" do
    sign_in_as
    [ {}, { groupPiastres: 0 }, { groupPiastres: 1.5 }, { privatePiastres: "100" }, { groupPiastres: 100_000_001 } ].each do |bad|
      save(bad)
      assert_response :bad_request, "expected 400 for #{bad.inspect}"
    end
    assert_nil @branch.reload.single_group_price_piastres
  end

  test "an academy coach gets 403" do
    sign_in_as(owner: false)
    save({ groupPiastres: 15_000 })
    assert_response :forbidden
  end

  test "the branch list shows each branch's prices" do
    sign_in_as
    @branch.update!(single_group_price_piastres: 15_000)
    get "/provider/branches", headers: { "Authorization" => "Bearer #{@token}" }
    assert_response :ok
    assert_equal({ "groupPiastres" => 15_000, "privatePiastres" => nil }, response.parsed_body["data"]["branches"].first["singlePrices"])
  end
end
