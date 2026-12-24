require "test_helper"

# Packages per branch, Task 3: in branch mode every session package belongs to one active branch of the provider; in
# academy mode none does (as before).
class ProviderApp::PackagesBranchTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @provider = give_sports(Provider.create!(name: "Acad", kind: "academy", status: "approved", packages_by: "branch"), "swimming")
    @maadi = Branch.create!(provider: @provider, name: "Maadi", status: "active")
    @zayed = Branch.create!(provider: @provider, name: "Zayed", status: "active")
    @owner = GymUser.create!(provider: @provider, name: "O", phone: "+201099771144", password_hash: HASH, is_owner: true, status: "active")
    give_sports(@owner, "swimming")
    @token = ProviderApp::AccessToken.sign(@owner.id)
    [ 0, 2, 4 ].each do |day|
      [ @maadi, @zayed ].each do |b|
        AvailabilityRule.create!(provider: @provider, branch: b, kind: "group", weekday: day, start_time: "10:00", end_time: "11:00",
                                 capacity: 5, published: true, sport_id: sport_id("swimming"), coach_id: @owner.id)
      end
    end
  end

  def body(**extra) = { name: "8 sessions", durationDays: 30, pricePiastres: 120_000, sessionCount: 8, bookingType: "group",
                        sport: "swimming" }.merge(extra)
  def headers = { "Authorization" => "Bearer #{@token}" }
  def create_package(**extra) = post("/provider/packages", params: body(**extra), headers: headers, as: :json)
  def error = response.parsed_body["error"]

  test "branch mode: a package needs one of the provider's active branches" do
    create_package
    assert_response :bad_request
    assert_equal "invalid branch", error

    @zayed.update!(status: "hidden")
    create_package(branchId: @zayed.id)
    assert_response :bad_request
    assert_equal "invalid branch", error

    create_package(branchId: @maadi.id)
    assert_response :created
    assert_equal @maadi.id, response.parsed_body["data"]["package"]["branchId"]
    assert_equal @maadi.id, ProviderPackage.last.branch_id
  end

  test "branch mode: another provider's branch is not found" do
    other = Provider.create!(name: "Other", kind: "academy", status: "approved")
    theirs = Branch.create!(provider: other, name: "Theirs", status: "active")
    create_package(branchId: theirs.id)
    assert_response :not_found
    assert_equal 0, @provider.provider_packages.count
  end

  test "academy mode: a branch is refused and the package has none" do
    @provider.update!(packages_by: "academy")
    create_package(branchId: @maadi.id)
    assert_response :bad_request
    assert_equal "invalid branch", error

    create_package
    assert_response :created
    assert_nil response.parsed_body["data"]["package"]["branchId"]
  end

  test "the branch can change before a sale but not after" do
    create_package(branchId: @maadi.id)
    id = response.parsed_body["data"]["package"]["id"]
    patch "/provider/packages/#{id}", params: body(branchId: @zayed.id), headers: headers, as: :json
    assert_response :ok
    assert_equal @zayed.id, ProviderPackage.find(id).branch_id

    client = Client.create!(phone: "+201088800001", password_hash: HASH, full_name: "C", status: "active")
    Subscription.create!(client_id: client.id, partner_type: "training", provider_id: @provider.id, provider_package_id: id,
                         status: "active", price_piastres: 120_000, commission_percent: 10, commission_piastres: 12_000,
                         sessions_total: 8, starts_at: 1.day.ago, ends_at: 29.days.from_now)
    patch "/provider/packages/#{id}", params: body(branchId: @maadi.id), headers: headers, as: :json
    assert_response :conflict
    assert_equal "The branch can't change after a sale.", error
    assert_equal @zayed.id, ProviderPackage.find(id).branch_id

    patch "/provider/packages/#{id}", params: body(branchId: @zayed.id, name: "8 sessions, new name"), headers: headers, as: :json
    assert_response :ok
  end

  test "a package at a branch hidden later can still be edited in place, but not moved to a hidden branch" do
    create_package(branchId: @zayed.id)
    id = response.parsed_body["data"]["package"]["id"]
    @zayed.update!(status: "hidden")
    patch "/provider/packages/#{id}", params: body(branchId: @zayed.id, pricePiastres: 130_000), headers: headers, as: :json
    assert_response :ok
    assert_equal 130_000, ProviderPackage.find(id).price_piastres

    create_package(branchId: @maadi.id)
    other = response.parsed_body["data"]["package"]["id"]
    patch "/provider/packages/#{other}", params: body(branchId: @zayed.id), headers: headers, as: :json
    assert_response :bad_request
    assert_equal "invalid branch", error
  end

  test "the fit note looks only at the package's own branch" do
    AvailabilityRule.where(branch: @zayed).delete_all
    create_package(branchId: @maadi.id)
    fit = response.parsed_body["data"]["package"]["fit"]
    assert_equal "ok", fit["status"]
    assert_equal [ @maadi.id ], fit["branches"].map { _1["branchId"] }
    assert_empty fit["noTimesBranches"]
  end
end
