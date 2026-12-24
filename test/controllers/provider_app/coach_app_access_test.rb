require "test_helper"
require "support/queued_codes"

# A2 Task 1: an academy coach whose app access is off can't get in by any door, with the answers a wrong password or an
# unknown phone gets (nothing leaks). Owners always have access (a CHECK in migration 0132).
class ProviderApp::CoachAppAccessTest < ActionDispatch::IntegrationTest
  include QueuedCodes

  PASSWORD = "Demo@12345".freeze
  HASH = CoachApp::Password.digest(PASSWORD)
  COACH = "+201012347001".freeze
  INVITED = "+201012347002".freeze
  UNKNOWN = "+201012347099".freeze

  setup do
    @academy = Provider.create!(name: "Access Academy", kind: "academy", status: "approved")
    Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201012347000", password_hash: HASH,
                             is_owner: true, status: "active")
    @coach = GymUser.create!(provider: @academy, name: "Sara", phone: COACH, password_hash: HASH, status: "active")
  end

  def local(e164) = e164.sub("+20", "0")
  def data = response.parsed_body["data"]
  def no_access!(user) = user.update_columns(app_access: false)

  def provider_login(phone = COACH)
    post "/provider/auth/login", params: { phone: local(phone), country: "EG", password: PASSWORD }, as: :json
  end

  def unified_login(phone = COACH)
    post "/auth/login", params: { phone: local(phone), country: "EG", password: PASSWORD }, as: :json
  end

  def assert_failure(status, message)
    assert_response status
    assert_equal({ "success" => false, "error" => message }, response.parsed_body)
  end

  test "with access the coach signs in on both doors" do
    provider_login
    assert_response :ok
    unified_login
    assert_response :ok
  end

  test "without access the provider login answers like a wrong password" do
    no_access!(@coach)
    provider_login
    assert_failure 401, "invalid credentials"
  end

  test "without access the shared login answers like a wrong password" do
    no_access!(@coach)
    unified_login
    assert_failure 401, "invalid credentials"
  end

  test "without access a refresh token stops working" do
    provider_login
    refresh = data["refreshToken"]
    no_access!(@coach)

    post "/provider/auth/refresh", params: { refreshToken: refresh }, as: :json
    assert_failure 401, "invalid refresh token"
  end

  test "without access a live access token stops working on the next request" do
    provider_login
    token = data["accessToken"]
    get "/provider/me", headers: { "Authorization" => "Bearer #{token}" }
    assert_response :ok

    no_access!(@coach)
    get "/provider/me", headers: { "Authorization" => "Bearer #{token}" }
    assert_failure 401, "unauthorized"
  end

  test "without access a password reset answers like an unknown phone and queues no code" do
    post "/auth/password-reset/request", params: { phone: local(UNKNOWN), country: "EG", lang: "en" }, as: :json
    unknown = response.parsed_body.merge("data" => response.parsed_body["data"].except("devCode"))
    no_access!(@coach)

    post "/auth/password-reset/request", params: { phone: local(COACH), country: "EG", lang: "en" }, as: :json
    assert_response :ok
    assert_equal unknown, response.parsed_body.merge("data" => response.parsed_body["data"].except("devCode"))
    assert_empty queued_codes(COACH)
  end

  test "an invited coach whose access was switched off gets 403 no app access" do
    invited = GymUser.create!(provider: @academy, name: "Mona", phone: INVITED, status: "invited")
    no_access!(invited)

    post "/provider/auth/activate/request-otp", params: { phone: local(INVITED), country: "EG" }, as: :json
    assert_failure 403, "no app access"
    assert_empty queued_codes(INVITED)
    post "/provider/auth/activate", params: { phone: local(INVITED), country: "EG", code: "123456", password: PASSWORD }, as: :json
    assert_failure 403, "no app access"
  end

  test "an invited coach with access still asks for a code" do
    GymUser.create!(provider: @academy, name: "Mona", phone: INVITED, status: "invited")
    post "/provider/auth/activate/request-otp", params: { phone: local(INVITED), country: "EG" }, as: :json
    assert_response :ok
  end

  test "an active coach added without access has no pending invite" do
    no_access!(@coach)
    post "/provider/auth/activate/request-otp", params: { phone: local(COACH), country: "EG" }, as: :json
    assert_failure 404, "no pending invite"
  end

  test "an owner can't be without access" do
    assert_raises(ActiveRecord::StatementInvalid) { @owner.update_columns(app_access: false) }
  end
end
