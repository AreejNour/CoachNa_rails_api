require "test_helper"

class ProviderApp::ActivationsControllerTest < ActionDispatch::IntegrationTest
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

  def record_code_language
    sent = []
    original = CoachApp::OtpSender.method(:deliver)
    CoachApp::OtpSender.define_singleton_method(:deliver) { |phone, code, lang = nil| sent << [ phone, code, lang ] }
    yield
    sent
  ensure
    CoachApp::OtpSender.define_singleton_method(:deliver, original)
  end

  test "request-otp passes lang to the sender" do
    sent = record_code_language { post "/provider/auth/activate/request-otp", params: { phone: LOCAL, country: "EG", lang: "en" }, as: :json }

    assert_response :ok
    assert_equal [ [ E164, sent.first[1], "en" ] ], sent
  end

  test "request-otp without lang still sends the code" do
    sent = record_code_language { post "/provider/auth/activate/request-otp", params: { phone: LOCAL, country: "EG" }, as: :json }

    assert_response :ok
    assert_equal 1, sent.size
    assert_includes [ nil, "ar" ], sent.first[2]
  end

end
