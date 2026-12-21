require "test_helper"

class ProviderApp::SportListControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    provider = Provider.create!(name: "P", kind: "trainer", status: "incomplete")
    owner = GymUser.create!(provider: provider, name: "Owner", phone: "+201099770001",
                            password_hash: HASH, is_owner: true, status: "active")
    @token = ProviderApp::AccessToken.sign(owner.id)
  end

  test "a signed-in coach gets every sport in position order, hidden ones marked" do
    Sport.where(key: "yoga").update_all(shown: false)

    get "/provider/sports", headers: { "Authorization" => "Bearer #{@token}" }

    assert_response :ok
    sports = response.parsed_body["data"]["sports"]
    assert_equal 11, sports.size
    assert_equal "swimming", sports.first["key"]
    assert_equal (1..11).to_a, sports.map { |s| s["position"] }
    assert_equal %w[id key name_en name_ar icon position shown].sort, sports.first.keys.sort
    yoga = sports.find { |s| s["key"] == "yoga" }
    assert_equal false, yoga["shown"]
    assert_equal "اليوجا", yoga["name_ar"]
    assert_equal true, sports.first["shown"]
  end

  test "an academy coach (not the owner) may read the list too" do
    academy = Provider.create!(name: "A", kind: "academy", status: "approved")
    coach = GymUser.create!(provider: academy, name: "Sara", phone: "+201099770002", password_hash: HASH,
                            status: "active", coaches: true, approval_status: "waiting")

    get "/provider/sports", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(coach.id)}" }

    assert_response :ok
    assert_equal 11, response.parsed_body["data"]["sports"].size
  end

  test "signing in is required" do
    get "/provider/sports"
    assert_response :unauthorized
  end
end
