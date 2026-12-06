require "test_helper"

class CoachApp::SettingsControllerTest < ActionDispatch::IntegrationTest
  ALL_ON = { "messages" => true, "newClients" => true, "reviews" => true }.freeze

  setup { @coach = Coach.create!(phone: "+201012348101", password_hash: "h", full_name: "Karim") }

  def auth = { "Authorization" => "Bearer #{CoachApp::AccessToken.sign(@coach.id)}" }
  def data = response.parsed_body["data"]
  def update(body) = patch("/coach/settings/notifications", params: body.to_json,
                                                            headers: auth.merge("Content-Type" => "application/json"))

  test "needs a token" do
    get "/coach/settings/notifications"
    assert_response :unauthorized
    patch "/coach/settings/notifications", params: { messages: false }
    assert_response :unauthorized
  end

  test "a new coach has every switch on" do
    get "/coach/settings/notifications", headers: auth

    assert_response :ok
    assert_equal ALL_ON, data
  end

  test "a partial update changes only the keys sent and returns all three" do
    update(messages: false)

    assert_response :ok
    assert_equal ALL_ON.merge("messages" => false), data
    update(reviews: false)
    assert_equal({ "messages" => false, "newClients" => true, "reviews" => false }, data)
    assert_equal({ "messages" => false, "newClients" => true, "reviews" => false }, @coach.reload.notification_prefs)
  end

  test "refuses non-boolean values and unknown keys, changing nothing" do
    [ { messages: "no" }, { messages: nil }, { reviews: 0 }, { other: true }, {} ].each do |body|
      update(body)

      assert_response :bad_request
      assert_equal({ "success" => false, "error" => "validation failed" }, response.parsed_body)
    end
    assert_equal ALL_ON, @coach.reload.notification_prefs
  end

  test "a stored value missing a key reads as on" do
    @coach.update_column(:notification_prefs, { "messages" => false })

    get "/coach/settings/notifications", headers: auth
    assert_equal ALL_ON.merge("messages" => false), data
  end
end
