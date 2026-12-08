require "test_helper"

class AuthControllerTest < ActionDispatch::IntegrationTest
  E164_COACH    = "+201055500001"
  E164_PROVIDER = "+201055500002"
  PASSWORD      = "password1"

  setup do
    @coach = Coach.create!(
      phone: E164_COACH,
      password_hash: CoachApp::Password.digest(PASSWORD),
      full_name: "Test Coach",
      email: "testcoach@example.com"
    )

    @provider = Provider.create!(name: "Test Gym", kind: "gym", status: "incomplete")
    Branch.create!(provider: @provider, name: "Test Gym", status: "active")
    @gym_user = GymUser.create!(
      provider: @provider,
      name: "Gym Owner",
      phone: E164_PROVIDER,
      password_hash: CoachApp::Password.digest(PASSWORD),
      is_owner: true,
      status: "active"
    )
  end

  def login(phone:, country: "EG", password: PASSWORD)
    post "/auth/login", params: { phone: phone, country: country, password: password }, as: :json
  end

  def data = response.parsed_body["data"]

  def assert_failure(status, message)
    assert_response status
    assert_equal({ "success" => false, "error" => message }, response.parsed_body)
  end

  # 1. Coach match
  test "returns type coach with tokens when phone belongs to a coach" do
    login(phone: "01055500001")

    assert_response :ok
    assert_equal "coach", data["type"]
    assert data["coach"].present?, "data.coach should be present"
    assert data["accessToken"].present?, "accessToken should be present"
    assert data["refreshToken"].present?, "refreshToken should be present"
    assert_equal @coach.id, data["coach"]["id"]
    assert_no_match(/password|password_hash|\$2a\$/, response.body)
  end

  # 2. Provider match
  test "returns type provider with tokens when phone belongs to a gym_user" do
    login(phone: "01055500002")

    assert_response :ok
    assert_equal "provider", data["type"]
    assert data["provider"].present?, "data.provider should be present"
    assert data["user"].present?, "data.user should be present"
    assert data["accessToken"].present?, "accessToken should be present"
    assert data["refreshToken"].present?, "refreshToken should be present"
    assert_equal @gym_user.id, data["user"]["id"]
    assert_equal @provider.id, data["provider"]["id"]
    assert_no_match(/password|password_hash|\$2a\$/, response.body)
  end

  # 3. Unknown phone
  test "returns 401 invalid credentials for unknown phone" do
    login(phone: "01055500099")

    assert_failure :unauthorized, "invalid credentials"
  end

  # 4. Correct phone, wrong password
  test "returns 401 invalid credentials for correct phone but wrong password" do
    login(phone: "01055500001", password: "wrongpassword")

    assert_failure :unauthorized, "invalid credentials"
  end
end
