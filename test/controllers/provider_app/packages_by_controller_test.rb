require "test_helper"

# Packages per branch, Task 2: PATCH /provider/packages-by { packagesBy } — the owner chooses one list of packages and
# prices for every branch ("academy") or each branch its own ("branch").
class ProviderApp::PackagesByControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  def sign_in_as(owner: true, kind: "academy", branches: 2)
    @provider = give_sports(Provider.create!(name: "Acad", kind: kind, status: "approved"), "swimming")
    @branches = (1..branches).map { |i| Branch.create!(provider: @provider, name: "B#{i}", status: "active") }
    @user = GymUser.create!(provider: @provider, name: "U", phone: "+201099771133", password_hash: HASH,
                            is_owner: owner, status: "active")
    @token = ProviderApp::AccessToken.sign(@user.id)
  end

  def patch_setting(body)
    patch "/provider/packages-by", params: body, headers: { "Authorization" => "Bearer #{@token}" }, as: :json
  end

  def package!(archived: false)
    ProviderPackage.create!(provider: @provider, name: "8 sessions", duration_days: 30, price_piastres: 120_000,
                            session_count: 8, booking_type: "group", sport_id: sport_id("swimming"),
                            archived_at: archived ? Time.current : nil)
  end

  test "the owner switches to branch with two branches and no packages" do
    sign_in_as
    patch_setting({ packagesBy: "branch" })
    assert_response :ok
    assert_equal "branch", response.parsed_body["data"]["provider"]["packagesBy"]
    assert_equal "branch", @provider.reload.packages_by
  end

  test "a package on sale refuses the change, an archived one does not" do
    sign_in_as
    package!
    patch_setting({ packagesBy: "branch" })
    assert_response :conflict
    assert_equal "Remove your packages first.", response.parsed_body["error"]
    assert_equal "academy", @provider.reload.packages_by

    ProviderPackage.update_all(archived_at: Time.current)
    patch_setting({ packagesBy: "branch" })
    assert_response :ok
  end

  test "one active branch can't switch to branch, but can switch back to academy" do
    sign_in_as(branches: 1)
    patch_setting({ packagesBy: "branch" })
    assert_response :conflict
    assert_equal "Add a second branch first.", response.parsed_body["error"]

    @provider.update!(packages_by: "branch")
    patch_setting({ packagesBy: "academy" })
    assert_response :ok
    assert_equal "academy", @provider.reload.packages_by
  end

  test "a hidden branch doesn't count as a second branch" do
    sign_in_as
    @branches.last.update!(status: "hidden")
    patch_setting({ packagesBy: "branch" })
    assert_response :conflict
    assert_equal "Add a second branch first.", response.parsed_body["error"]
  end

  test "a private coach with two places may switch" do
    sign_in_as(kind: "trainer")
    patch_setting({ packagesBy: "branch" })
    assert_response :ok
    assert_equal "branch", @provider.reload.packages_by
  end

  test "an academy coach gets 403" do
    sign_in_as(owner: false)
    patch_setting({ packagesBy: "branch" })
    assert_response :forbidden
    assert_equal "academy", @provider.reload.packages_by
  end

  test "anything but the two choices gets 400" do
    sign_in_as
    [ "x", nil, "", 1, [ "branch" ], "coach" ].each do |bad|
      patch_setting({ packagesBy: bad })
      assert_response :bad_request, "expected 400 for #{bad.inspect}"
    end
    assert_equal "academy", @provider.reload.packages_by
  end

  test "the provider json says academy by default" do
    sign_in_as
    get "/provider/me", headers: { "Authorization" => "Bearer #{@token}" }
    assert_response :ok
    assert_equal "academy", response.parsed_body["data"]["provider"]["packagesBy"]
  end
end
