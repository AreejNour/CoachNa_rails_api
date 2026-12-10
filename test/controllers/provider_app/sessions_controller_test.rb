require "test_helper"

class ProviderApp::SessionsControllerTest < ActionDispatch::IntegrationTest
  # Hashed by bcryptjs: a gym_user who signed up via Node logs in here.
  NODE_HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S"
  PASSWORD   = "Demo@12345"
  E164       = "+201012345690"

  setup do
    @provider = Provider.create!(name: "Test Gym", kind: "gym", status: "incomplete")
    Branch.create!(provider: @provider, name: "Test Gym", status: "active")
    @gym_user = GymUser.create!(
      provider: @provider, name: "Gym Owner", phone: E164,
      password_hash: NODE_HASH, is_owner: true, status: "active"
    )
  end

  def login(phone: "01012345690", country: "EG", password: PASSWORD)
    post "/provider/auth/login", params: { phone: phone, country: country, password: password }, as: :json
  end

  def refresh(token) = post("/provider/auth/refresh", params: { refreshToken: token }, as: :json)
  def logout(token)  = post("/provider/auth/logout",  params: { refreshToken: token }, as: :json)
  def data = response.parsed_body["data"]

  def assert_failure(status, message)
    assert_response status
    assert_equal({ "success" => false, "error" => message }, response.parsed_body)
  end

  # --- login

  test "a gym_user with a Node hash logs in and gets contract fields" do
    login

    assert_response :ok
    assert_equal %w[accessToken provider refreshToken user], data.keys.sort
    assert_equal @gym_user.id, data["user"]["id"]
    assert_equal "Gym Owner",  data["user"]["name"]
    assert_equal @gym_user.id, ProviderApp::AccessToken.verify(data["accessToken"])
    assert_no_match(/\$2a\$|password/, response.body)
  end

  test "data.provider contains kind and name" do
    login

    assert_response :ok
    assert_equal "gym",      data["provider"]["kind"]
    assert_equal "Test Gym", data["provider"]["name"]
  end

  test "data.user contains isOwner true" do
    login

    assert_response :ok
    assert_equal true, data["user"]["isOwner"]
  end

  [ "01012345690", "+201012345690", "٠١٠١٢٣٤٥٦٩٠" ].each do |phone|
    test "login accepts the phone written as #{phone}" do
      login(phone: phone)

      assert_response :ok
    end
  end

  test "wrong password gives 401 invalid credentials" do
    login(password: "wrong-password")

    assert_failure :unauthorized, "invalid credentials"
  end

  test "unknown phone gives 401 invalid credentials" do
    login(phone: "01012345691")

    assert_failure :unauthorized, "invalid credentials"
  end

  test "a gym_user row with an unusable hash gets a refusal, not a 500" do
    @gym_user.update!(password_hash: "x")
    login

    assert_failure :unauthorized, "invalid credentials"
  end

  test "an invalid phone is refused" do
    login(phone: "123")

    assert_failure :bad_request, "invalid phone"
  end

  test "bad fields are validation failed" do
    [ { password: nil }, { password: "" }, { password: 12345678 }, { phone: nil }, { phone: [ "x" ] }, { country: "XX" } ].each do |fields|
      login(**fields)

      assert_failure :bad_request, "validation failed"
    end
  end

  # --- refresh

  test "refresh returns a new pair and the old token stops working" do
    login
    first = data["refreshToken"]

    refresh(first)
    assert_response :ok
    assert_equal %w[accessToken refreshToken], data.keys.sort
    assert_equal @gym_user.id, ProviderApp::AccessToken.verify(data["accessToken"])
    assert_not_equal first, data["refreshToken"]

    refresh(first)
    assert_failure :unauthorized, "invalid refresh token"
  end

  test "the new refresh token works" do
    login
    refresh(data["refreshToken"])
    refresh(data["refreshToken"])

    assert_response :ok
  end

  test "refresh refuses an unknown token" do
    refresh("unknown")

    assert_failure :unauthorized, "invalid refresh token"
  end

  test "refresh and logout refuse a missing or non-string token" do
    [ nil, "", 5, [ "x" ] ].each do |token|
      refresh(token)
      assert_failure :bad_request, "validation failed"

      logout(token)
      assert_failure :bad_request, "validation failed"
    end
  end

  # --- logout

  test "logout revokes the token" do
    login
    token = data["refreshToken"]

    logout(token)
    assert_response :ok
    assert_equal({ "success" => true, "data" => {} }, response.parsed_body)

    refresh(token)
    assert_failure :unauthorized, "invalid refresh token"
  end

  test "logout with an unknown token is still 200" do
    logout("unknown")

    assert_response :ok
  end
  test "a removed member cannot log in or refresh" do
    login
    refresh_token = data["refreshToken"]
    @gym_user.update!(status: "removed")

    login
    assert_failure 401, "invalid credentials"
    refresh(refresh_token)
    assert_failure 401, "invalid refresh token"
  end
  test "login finds the live account when an old removed row shares the phone" do
    @gym_user.update!(status: "removed")
    other = Provider.create!(name: "New Home", kind: "trainer", status: "incomplete")
    live = GymUser.create!(provider: other, name: "Live", phone: E164, password_hash: NODE_HASH, is_owner: true, status: "active")

    login
    assert_response :ok
    assert_equal live.id, data["user"]["id"]
  end

  test "the 11th login attempt from one IP is throttled with 429" do
    store = ActiveSupport::Cache::MemoryStore.new
    swap_method(Rails, :cache, -> { store }) do
      10.times { |i| login(phone: "0101234#{5000 + i}", password: "wrong") ; assert_response :unauthorized }
      login(phone: "01012349999", password: "wrong")
      assert_failure :too_many_requests, "too many attempts"
    end
  end

  test "the 11th login attempt for one phone is throttled even from other IPs" do
    store = ActiveSupport::Cache::MemoryStore.new
    swap_method(Rails, :cache, -> { store }) do
      10.times do |i|
        post "/provider/auth/login", params: { phone: "01012345690", country: "EG", password: "wrong" }, as: :json,
             headers: { "REMOTE_ADDR" => "10.0.0.#{i + 1}" }
        assert_response :unauthorized
      end
      post "/provider/auth/login", params: { phone: "+201012345690", country: "EG", password: PASSWORD }, as: :json,
           headers: { "REMOTE_ADDR" => "10.0.1.1" }
      assert_failure :too_many_requests, "too many attempts"
    end
  end
end
