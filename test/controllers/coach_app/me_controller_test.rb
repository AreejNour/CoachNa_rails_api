require "test_helper"

class CoachApp::MeControllerTest < ActionDispatch::IntegrationTest
  setup { @coach = Coach.create!(phone: "+201012345682", password_hash: "x", full_name: "Karim") }

  def me(header) = get("/coach/me", headers: header ? { "Authorization" => header } : {})

  def bearer(token) = "Bearer #{token}"

  def claims(**overrides)
    now = Time.now.to_i
    { sub: @coach.id, type: "coach", iat: now, exp: now + 900 }.merge(overrides)
  end

  def secret = ENV.fetch("JWT_ACCESS_SECRET")

  def assert_unauthorized
    assert_response :unauthorized
    assert_equal({ "success" => false, "error" => "unauthorized" }, response.parsed_body)
  end

  test "returns the coach for a valid token" do
    me(bearer(CoachApp::AccessToken.sign(@coach.id)))

    assert_response :ok
    assert_equal @coach.id, response.parsed_body["data"]["coach"]["id"]
    assert_no_match(/password|commission/i, response.body)
  end

  test "refuses a missing header" do
    me(nil)

    assert_unauthorized
  end

  test "refuses a header that isn't Bearer" do
    me("Basic #{CoachApp::AccessToken.sign(@coach.id)}")

    assert_unauthorized
  end

  test "refuses an empty Bearer token" do
    me("Bearer ")

    assert_unauthorized
  end

  test "refuses an expired token" do
    me(bearer(JWT.encode(claims(exp: 1.minute.ago.to_i), secret, "HS256")))

    assert_unauthorized
  end

  test "refuses a client's token" do
    me(bearer(JWT.encode(claims(type: "client"), secret, "HS256")))

    assert_unauthorized
  end

  test "refuses a token for a coach who no longer exists" do
    token = CoachApp::AccessToken.sign(@coach.id)
    @coach.destroy!
    me(bearer(token))

    assert_unauthorized
  end

  test "refuses a token whose sub isn't a coach id" do
    me(bearer(CoachApp::AccessToken.sign("not-a-uuid")))

    assert_unauthorized
  end

  # --- PUT /coach/me/email

  setup { @coach.update_columns(password_hash: BCrypt::Password.create("current-pass", cost: 4)) }

  test "a new email needs the current password; keeping your own doesn't" do
    [ "wrong-pass", nil, 5 ].each do |password|
      put_email("stolen@example.com", password: password)
      assert_response :unprocessable_entity
      assert_equal "wrong_password", response.parsed_body["error"]
    end
    assert_not_equal "stolen@example.com", @coach.reload.email

    put_email("mine@example.com")
    put_email("mine@example.com", password: nil)
    assert_response :ok
  end

  def put_email(email, password: "current-pass", token: CoachApp::AccessToken.sign(@coach.id))
    put "/coach/me/email", as: :json, headers: { "Authorization" => bearer(token) }, params: { email: email, currentPassword: password }
  end

  test "sets the email in every status and leaves the phone login alone" do
    %w[incomplete pending_review approved rejected suspended deactivated].each_with_index do |status, i|
      @coach.update_columns(status: status)
      put_email("karim#{i}@example.com")

      assert_response :ok, status
      assert_equal "karim#{i}@example.com", response.parsed_body["data"]["coach"]["email"]
      assert_equal "karim#{i}@example.com", @coach.reload.email
      assert_equal "+201012345682", @coach.phone
    end
  end

  test "a taken email is 409" do
    Coach.create!(phone: "+201012345683", email: "taken@example.com", password_hash: "x", full_name: "Other")
    put_email("taken@example.com")

    assert_response :conflict
    assert_equal({ "success" => false, "error" => "email already registered" }, response.parsed_body)
  end

  test "a bad email is 400 and requires a coach" do
    [ "nope", "", nil, 5 ].each do |value|
      put_email(value)

      assert_response :bad_request
    end
    put "/coach/me/email", as: :json, params: { email: "a@b.co" }
    assert_response :unauthorized
  end
end
