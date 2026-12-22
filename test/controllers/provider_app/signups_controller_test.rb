require "test_helper"
require "support/queued_codes"

class ProviderApp::SignupsControllerTest < ActionDispatch::IntegrationTest
  include QueuedCodes

  LOCAL   = "01012345674"
  E164    = "+201012345674"
  PASSWORD = "Demo@12345"

  def request_otp(phone: LOCAL, country: "EG")
    post "/provider/auth/signup/request-otp", params: { phone: phone, country: country }, as: :json
  end

  def check_otp(**overrides)
    post "/provider/auth/signup/check-otp", as: :json, params: { phone: LOCAL, country: "EG", code: "123456" }.merge(overrides)
  end

  def verify(**overrides)
    post "/provider/auth/signup/verify", as: :json, params: {
      phone: LOCAL, country: "EG", code: "123456", password: PASSWORD, name: "Nour Gym", kind: "academy", ownerName: "Nour Hassan"
    }.merge(overrides)
  end

  def add_code(code: "123456", phone: E164, **attributes)
    PhoneVerification.create!({
      phone: phone, account_type: "provider", code_hash: Digest::SHA256.hexdigest(code), expires_at: 5.minutes.from_now
    }.merge(attributes))
  end

  def assert_failure(status, message)
    assert_response status
    assert_equal({ "success" => false, "error" => message }, response.parsed_body)
  end

  def data = response.parsed_body["data"]

  # --- switched off

  test "with academies off only a private coach signs up, with the same code" do
    switch_features(off: %w[academies])
    request_otp
    assert_response :ok

    PhoneVerification.delete_all
    add_code
    verify
    assert_failure :forbidden, "feature off"
    assert_not GymUser.exists?(phone: E164)
    verify(kind: "trainer")
    assert_response :created
  end

  test "with private coaches off a sign-up that names no kind is refused" do
    switch_features(off: %w[private_coaches])
    add_code
    verify(kind: nil)
    assert_failure :forbidden, "feature off"
    verify
    assert_response :created
  end

  test "with every kind off no code is sent or checked" do
    switch_features(off: %w[academies private_coaches gyms])
    request_otp
    assert_failure :forbidden, "feature off"
    assert_not PhoneVerification.exists?(phone: E164)
    add_code
    check_otp
    assert_failure :forbidden, "feature off"
  end

  # --- request-otp

  test "request-otp returns the expiry and, outside production, the code" do
    request_otp

    assert_response :ok
    assert_equal 300, data["expiresInSeconds"]
    assert_match(/\A\d{6}\z/, data["devCode"])
    assert PhoneVerification.exists?(phone: E164, account_type: "provider")
  end

  test "request-otp refuses an invalid phone" do
    request_otp(phone: "123")

    assert_failure :bad_request, "invalid phone"
  end

  # --- check-otp

  test "check-otp accepts the right code without consuming it" do
    add_code
    check_otp

    assert_response :ok
    assert_equal({ "success" => true, "data" => {} }, response.parsed_body)
  end

  test "check-otp reports a wrong code" do
    add_code
    check_otp(code: "000000")

    assert_failure :bad_request, "invalid code"
  end

  # --- verify

  test "verify creates the provider, gym_user and returns contract fields including tokens" do
    add_code
    verify

    assert_response :created
    gym_user = GymUser.find_by!(phone: E164)
    assert gym_user.is_owner
    assert_equal "academy", gym_user.provider.kind
    assert_equal %w[accessToken provider refreshToken user], data.keys.sort
    assert_equal "academy", data["provider"]["kind"]
    assert_equal true,       data["user"]["isOwner"]
    assert ProviderApp::AccessToken.verify(data["accessToken"])
    assert ProviderApp::RefreshTokens.rotate(data["refreshToken"])
  end

  test "verify without kind uses default trainer kind" do
    add_code
    verify(kind: nil)

    assert_response :created
    gym_user = GymUser.find_by!(phone: E164)
    assert_equal "trainer", gym_user.provider.kind
  end

  test "verify with a blank kind uses default trainer kind" do
    add_code
    verify(kind: "")

    assert_response :created
    assert_equal "trainer", data["provider"]["kind"]
  end

  test "verify with an unknown kind is refused" do
    add_code
    verify(kind: "spaceship")

    assert_failure 400, "validation failed"
    assert_nil GymUser.find_by(phone: E164)
  end

  test "verify with kind academy creates academy provider" do
    add_code
    verify(kind: "academy")

    assert_response :created
    assert_equal "academy", data["provider"]["kind"]
  end

  test "a wrong code is refused and no provider is created" do
    add_code
    verify(code: "000000")

    assert_failure :bad_request, "invalid code"
    assert_not GymUser.exists?(phone: E164)
  end

  test "an invalid phone is refused" do
    verify(phone: "123")

    assert_failure :bad_request, "invalid phone"
  end

  test "tokens returned by verify are valid" do
    add_code
    verify

    gym_user_id = data["user"]["id"]
    assert_equal gym_user_id, ProviderApp::AccessToken.verify(data["accessToken"])
  end

  test "the response never contains the password hash" do
    add_code
    verify

    assert_response :created
    assert_no_match(/passwordHash|password_hash|\$2a\$/, response.body)
  end

  test "academy verify names the owner with ownerName, not the academy name" do
    add_code
    verify(ownerName: "Mona Ali")

    assert_response :created
    gym_user = GymUser.find_by!(phone: E164)
    assert_equal "Mona Ali", gym_user.name
    assert_equal "Nour Gym", gym_user.provider.name
  end

  test "academy verify without ownerName is refused" do
    add_code
    verify(ownerName: nil)

    assert_failure :bad_request, "validation failed"
    assert_nil GymUser.find_by(phone: E164)
  end

  test "trainer verify ignores ownerName and uses the provider name" do
    add_code
    verify(kind: "trainer", ownerName: "Someone Else")

    assert_response :created
    assert_equal "Nour Gym", GymUser.find_by!(phone: E164).name
  end

  # --- the code goes through the `code` queue (Task 18)

  def request_otp_from(ip, **params)
    post "/provider/auth/signup/request-otp", params: { phone: LOCAL, country: "EG" }.merge(params), as: :json, headers: { "REMOTE_ADDR" => ip }
  end

  test "request-otp queues the code sealed, with lang and the request's IP, and answers at once with today's body" do
    sent = direct_sends { request_otp_from("41.33.1.2", lang: "en") }

    assert_response :ok
    assert_equal({ "success" => true, "data" => { "expiresInSeconds" => 300, "devCode" => data["devCode"] } }, response.parsed_body)
    assert_match(/\A\d{6}\z/, data["devCode"])
    assert_empty sent, "nobody waits for the send"
    codes = queued_codes(E164)
    assert_equal [ { phone: E164, code: data["devCode"], lang: "en", ip: "41.33.1.2" } ], codes.map { _1.slice(:phone, :code, :lang, :ip) }
    assert_equal %w[ip lang sealed v verificationId], codes.first[:keys]
    assert_equal PhoneVerification.find_by!(phone: E164, account_type: "provider").id, codes.first[:verification_id]
  end

  test "request-otp without lang queues the code in Arabic" do
    request_otp_from("41.33.1.3")

    assert_response :ok
    assert_equal [ [ E164, data["devCode"], "ar" ] ], queued_sends(E164)
  end

  test "request-otp refused (already registered) queues nothing" do
    GymUser.create!(provider: Provider.create!(name: "P", kind: "academy", status: "approved"), name: "X", phone: E164, password_hash: "x", status: "active")
    request_otp

    assert_failure :conflict, "phone already registered"
    assert_empty queued_codes(E164)
  end

  test "dev fallback: without CODE_QUEUE_KEY request-otp sends directly, as before, with the same body" do
    sent = lines = nil
    without_code_queue_key do
      lines = logged { sent = direct_sends { request_otp_from("41.33.1.4", lang: "en") } }
    end

    assert_response :ok
    assert_equal %w[devCode expiresInSeconds], data.keys.sort
    assert_equal [ [ E164, data["devCode"], "en" ] ], sent
    assert_empty queued_codes(E164)
    assert_includes lines, CodeQueue::DIRECT_SEND_WARNING
  end
end
