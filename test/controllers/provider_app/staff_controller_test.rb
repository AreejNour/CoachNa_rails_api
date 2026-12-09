require "test_helper"

class ProviderApp::StaffControllerTest < ActionDispatch::IntegrationTest
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "incomplete")
    @branch   = Branch.create!(provider: @provider, name: "Branch", status: "active")
    @owner = GymUser.create!(
      provider: @provider, name: "Owner", phone: "+201099882200",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S",
      is_owner: true, status: "active"
    )
    @token = ProviderApp::AccessToken.sign(@owner.id)
  end

  def auth_headers = { "Authorization" => "Bearer #{@token}" }
  def data = response.parsed_body["data"]

  test "index returns the provider's gym users scoped to the provider" do
    other = Provider.create!(name: "Other", kind: "trainer", status: "incomplete")
    theirs = GymUser.create!(provider: other, name: "Them", phone: "+201099882299",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S", is_owner: true, status: "active")

    get "/provider/staff", headers: auth_headers, as: :json

    assert_response :ok
    ids = data["staff"].map { _1["id"] }
    assert_includes ids, @owner.id
    assert_not_includes ids, theirs.id
  end

  test "index without token returns 401" do
    get "/provider/staff", as: :json
    assert_response :unauthorized
    assert_equal({ "success" => false, "error" => "unauthorized" }, response.parsed_body)
  end
  test "index leaves out removed members" do
    gone = GymUser.create!(provider: @provider, name: "Gone", phone: "+201099882277", status: "removed")
    get "/provider/staff", headers: auth_headers, as: :json

    assert_not_includes data["staff"].map { _1["id"] }, gone.id
  end
  test "index lists the owner and active members, not invited ones (schedule stays solo until coaches activate)" do
    invited = GymUser.create!(provider: @provider, name: "Invited", phone: "+201099882266", status: "invited")
    active = GymUser.create!(provider: @provider, name: "Active", phone: "+201099882255", status: "active",
                             password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S")
    get "/provider/staff", headers: auth_headers, as: :json

    ids = data["staff"].map { _1["id"] }
    assert_includes ids, @owner.id
    assert_includes ids, active.id
    assert_not_includes ids, invited.id
  end
  test "an academy's staff is its coaching members, invited ones included" do
    academy = Provider.create!(name: "Swim Academy", kind: "academy", status: "incomplete")
    Branch.create!(provider: academy, name: "Main", status: "active")
    owner = GymUser.create!(provider: academy, name: "Owner", phone: "+201099881100", is_owner: true, status: "active",
                            password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S")
    invited = GymUser.create!(provider: academy, name: "Sara", phone: "+201099881101", status: "invited")
    gone = GymUser.create!(provider: academy, name: "Gone", phone: "+201099881102", status: "removed")

    get "/provider/staff", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(owner.id)}" }, as: :json
    ids = data["staff"].map { _1["id"] }
    assert_equal [ owner.id, invited.id ].sort, ids.sort
    assert_not_includes ids, gone.id

    owner.update!(coaches: false)
    get "/provider/staff", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(owner.id)}" }, as: :json
    assert_equal [ invited.id ], data["staff"].map { _1["id"] }
  end
end
