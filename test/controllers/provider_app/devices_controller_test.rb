require "test_helper"

class ProviderApp::DevicesControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @provider = Provider.create!(name: "Trainer", kind: "trainer", status: "incomplete")
    @user = GymUser.create!(provider: @provider, name: "Owner", phone: "+201099887701", password_hash: HASH,
                            is_owner: true, status: "active")
    @auth = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@user.id)}" }
  end

  def register(token: "ExponentPushToken[prov]", platform: "ios", language: "ar", headers: @auth)
    post "/provider/devices", as: :json, headers: headers, params: { token: token, platform: platform, language: language }
  end

  test "registers a token as a provider device owned by the gym user" do
    register

    assert_response :ok
    row = DeviceToken.find_by!(token: "ExponentPushToken[prov]")
    assert_equal [ "provider", @user.id, "ios", "ar" ], [ row.owner_type, row.owner_id, row.platform, row.language ]
  end

  test "registering again upserts by token" do
    register
    register(platform: "android", language: "en")

    assert_equal 1, DeviceToken.where(token: "ExponentPushToken[prov]").count
    assert_equal [ "android", "en" ], DeviceToken.find_by!(token: "ExponentPushToken[prov]").then { [ _1.platform, _1.language ] }
  end

  test "rejects a bad platform and a missing token" do
    register(platform: "web")
    assert_response :bad_request
    register(token: "")
    assert_response :bad_request
  end

  test "needs a signed-in provider" do
    register(headers: {})
    assert_response :unauthorized
  end

  test "delete removes only the caller's own token" do
    register
    other = GymUser.create!(provider: @provider, name: "Other", phone: "+201099887702", password_hash: HASH, status: "active")
    other_auth = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(other.id)}" }

    delete "/provider/devices/ExponentPushToken%5Bprov%5D", headers: other_auth
    assert_equal 1, DeviceToken.where(token: "ExponentPushToken[prov]").count

    delete "/provider/devices/ExponentPushToken%5Bprov%5D", headers: @auth
    assert_response :ok
    assert_equal 0, DeviceToken.where(token: "ExponentPushToken[prov]").count
  end

  test "an academy coach can register a device too" do
    academy = Provider.create!(name: "Acad", kind: "academy", status: "approved")
    coach = GymUser.create!(provider: academy, name: "C", phone: "+201099887703", password_hash: HASH, status: "active",
                            coaches: true)
    register(headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(coach.id)}" })

    assert_response :ok
    assert_equal coach.id, DeviceToken.find_by!(token: "ExponentPushToken[prov]").owner_id
  end
end
