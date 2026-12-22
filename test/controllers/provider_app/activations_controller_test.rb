require "test_helper"
require "support/queued_codes"

class ProviderApp::ActivationsControllerTest < ActionDispatch::IntegrationTest
  include QueuedCodes

  LOCAL = "01012340001".freeze
  E164  = "+201012340001".freeze
  HASH  = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze
  PASSWORD = "Demo@12345".freeze

  setup do
    @academy = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @branch = Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201012340099", password_hash: HASH,
                             is_owner: true, status: "active")
    @coach = GymUser.create!(provider: @academy, name: "Sara", phone: E164, status: "invited")
  end

  def data = response.parsed_body["data"]

  def add_code(code: "123456")
    PhoneVerification.create!(phone: E164, account_type: "provider", code_hash: Digest::SHA256.hexdigest(code),
                              expires_at: 5.minutes.from_now)
  end

  def activate(code: "123456", password: PASSWORD)
    post "/provider/auth/activate", params: { phone: LOCAL, country: "EG", code: code, password: password }, as: :json
  end

  def assert_failure(status, message)
    assert_response status
    assert_equal message, response.parsed_body["error"]
  end

  test "an invited coach asks for a code" do
    post "/provider/auth/activate/request-otp", params: { phone: LOCAL, country: "EG" }, as: :json

    assert_response :ok
    assert data["expiresInSeconds"].positive?
    assert_equal 1, PhoneVerification.where(phone: E164, account_type: "provider").count
  end

  test "a phone with no pending invite gets 404" do
    post "/provider/auth/activate/request-otp", params: { phone: "01099990000", country: "EG" }, as: :json
    assert_failure 404, "no pending invite"
  end

  test "activating sets the password, makes the coach active and signs them in" do
    add_code
    activate

    assert_response :ok
    assert_equal [ @coach.id, false ], data["user"].values_at("id", "isOwner")
    assert data["accessToken"].present? && data["refreshToken"].present?
    @coach.reload
    assert_equal "active", @coach.status
    assert CoachApp::Password.verify(PASSWORD, @coach.password_hash)
  end

  test "an invited coach still activates while academies are switched off" do
    switch_features(off: %w[academies])
    add_code
    activate
    assert_response :ok
  end

  test "a wrong code is refused and the coach stays invited" do
    add_code
    activate(code: "000000")

    assert_response :bad_request
    assert_equal "invited", @coach.reload.status
  end

  test "a coach of a suspended academy cannot activate" do
    @academy.update!(status: "suspended")
    post "/provider/auth/activate/request-otp", params: { phone: LOCAL, country: "EG" }, as: :json
    assert_failure 403, "academy not available"

    add_code
    activate
    assert_failure 403, "academy not available"
  end

  test "an activated coach of a suspended academy cannot log in or refresh; the owner still can" do
    add_code
    activate
    refresh_token = data["refreshToken"]
    @academy.update!(status: "suspended")

    post "/provider/auth/login", params: { phone: LOCAL, country: "EG", password: PASSWORD }, as: :json
    assert_failure 403, "academy not available"
    post "/auth/login", params: { phone: LOCAL, country: "EG", password: PASSWORD }, as: :json
    assert_failure 403, "academy not available"
    post "/provider/auth/refresh", params: { refreshToken: refresh_token }, as: :json
    assert_response :unauthorized

    post "/provider/auth/login", params: { phone: "01012340099", country: "EG", password: PASSWORD }, as: :json
    assert_response :ok
  end

  # --- the code goes through the `code` queue (Task 18)

  def request_otp_from(ip, **params)
    post "/provider/auth/activate/request-otp", params: { phone: LOCAL, country: "EG" }.merge(params), as: :json, headers: { "REMOTE_ADDR" => ip }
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
  end

  test "request-otp without lang queues the code in Arabic" do
    request_otp_from("41.33.1.3")

    assert_response :ok
    assert_equal [ [ E164, data["devCode"], "ar" ] ], queued_sends(E164)
  end

  test "request-otp with no pending invite queues nothing" do
    @coach.update!(status: "active", password_hash: HASH)
    request_otp_from("41.33.1.5")

    assert_response :not_found
    assert_empty queued_codes(E164)
  end

  test "the queued code activates the account" do
    request_otp_from("41.33.1.6")
    activate(code: queued_codes(E164).first[:code])

    assert_response :ok
    assert_equal "active", @coach.reload.status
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
