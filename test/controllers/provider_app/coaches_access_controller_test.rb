require "test_helper"

# A2 Task 2: the owner adds and edits a coach with or without coach-app access through the coach app's API.
class ProviderApp::CoachesAccessControllerTest < ActionDispatch::IntegrationTest
  HASH = CoachApp::Password.digest("Demo@12345")

  setup do
    @academy = give_sports(Provider.create!(name: "Access Acad", kind: "academy", status: "approved"), :swimming)
    Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201011118000", password_hash: HASH,
                             is_owner: true, status: "active")
    @headers = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
  end

  def data = response.parsed_body["data"]

  def add(extra = {})
    post "/provider/coaches", params: { name: "Sara", phone: "01011118001", country: "EG", gender: "female", sports: %w[swimming] }.merge(extra),
                              headers: @headers, as: :json
  end

  test "added with no appAccess given: today's answer, with appAccess true" do
    add
    assert_response :created
    assert_equal [ "invited", true, true ], [ data["coach"]["status"], data["coach"]["appAccess"], data["inviteSmsSent"] ]
  end

  test "added with appAccess false: active, no invite, inviteSmsSent null" do
    add(appAccess: false)
    assert_response :created
    assert_equal [ "active", false ], data["coach"].values_at("status", "appAccess")
    assert data.key?("inviteSmsSent")
    assert_nil data["inviteSmsSent"]
  end

  test "added without a phone is refused on the phone" do
    add(phone: "", appAccess: false)
    assert_response :bad_request
  end

  test "the owner switches access off and on" do
    add
    id = data["coach"]["id"]
    patch "/provider/coaches/#{id}", params: { appAccess: false }, headers: @headers, as: :json
    assert_response :ok
    assert_equal false, data["coach"]["appAccess"]

    get "/provider/coaches", headers: @headers
    assert_equal false, data["coaches"].find { _1["id"] == id }["appAccess"]
    assert_equal true, data["coaches"].find { _1["id"] == @owner.id }["appAccess"]
  end

  test "the owner's own access can't be switched off" do
    patch "/provider/coaches/#{@owner.id}", params: { appAccess: false }, headers: @headers, as: :json
    assert_response :bad_request
  end
end
