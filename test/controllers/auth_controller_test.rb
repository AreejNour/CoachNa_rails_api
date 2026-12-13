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

  # 5. Provider with null password_hash — guard: gym_user.password_hash.present?
  # password_hash is NOT NULL at the DB level, so we insert via raw SQL to simulate a row
  # that reached this state through a data migration or external seed.
  test "returns 401 invalid credentials when gym_user has nil password_hash" do
    provider2 = Provider.create!(name: "No-Password Gym", kind: "gym", status: "incomplete")
    Branch.create!(provider: provider2, name: "No-Password Gym", status: "active")

    ActiveRecord::Base.connection.execute(<<~SQL)
      INSERT INTO gym_users (id, provider_id, name, phone, password_hash, is_owner, status, created_at, updated_at)
      VALUES (
        gen_random_uuid(),
        '#{provider2.id}',
        'Null Pass Owner',
        '+201055500003',
        '',
        true,
        'active',
        NOW(), NOW()
      )
    SQL
    # Blank string passes NOT NULL but password_hash.present? is false → guard fires → 401
    login(phone: "01055500003", password: "anypassword")

    assert_failure :unauthorized, "invalid credentials"
  end
  test "a removed academy coach is refused by the unified login" do
    @gym_user.update!(status: "removed")
    login(phone: "01055500002")

    assert_failure 401, "invalid credentials"
  end

  # Sign-in throttling (LoginRateLimit)
  def with_cache(&block)
    store = ActiveSupport::Cache::MemoryStore.new
    swap_method(Rails, :cache, -> { store }, &block)
  end

  test "the 11th sign-in for one phone is throttled, even from other IPs and with the right password" do
    with_cache do
      10.times do |i|
        post "/auth/login", params: { phone: "01055500001", country: "EG", password: "wrong" }, as: :json,
             headers: { "REMOTE_ADDR" => "10.0.0.#{i + 1}" }
        assert_response :unauthorized
      end
      post "/auth/login", params: { phone: E164_COACH, country: "EG", password: PASSWORD }, as: :json,
           headers: { "REMOTE_ADDR" => "10.0.1.1" }
      assert_failure :too_many_requests, "too many attempts"
    end
  end

  test "the 11th sign-in from one IP is throttled" do
    with_cache do
      10.times { |i| login(phone: "0105556#{1000 + i}", password: "wrong") }
      login(phone: E164_PROVIDER)
      assert_failure :too_many_requests, "too many attempts"
    end
  end

  test "LoginRateLimit.clear_phone frees that phone's sign-in budget, and only that phone's" do
    with_cache do
      10.times do |i|
        post "/auth/login", params: { phone: "01055500001", country: "EG", password: "wrong" }, as: :json,
             headers: { "REMOTE_ADDR" => "10.0.4.#{i + 1}" }
      end
      LoginRateLimit.clear_phone(E164_PROVIDER)
      post "/auth/login", params: { phone: "01055500001", country: "EG", password: PASSWORD }, as: :json,
           headers: { "REMOTE_ADDR" => "10.0.4.60" }
      assert_failure :too_many_requests, "too many attempts"

      LoginRateLimit.clear_phone(E164_COACH)
      post "/auth/login", params: { phone: "01055500001", country: "EG", password: PASSWORD }, as: :json,
           headers: { "REMOTE_ADDR" => "10.0.4.61" }
      assert_response :ok
    end
  end

  test "the sign-in routes share one budget per phone" do
    with_cache do
      paths = %w[/auth/login /coach/auth/login /provider/auth/login]
      10.times do |i|
        post paths[i % 3], params: { phone: E164_COACH, country: "EG", password: "wrong" }, as: :json,
             headers: { "REMOTE_ADDR" => "10.0.2.#{i + 1}" }
      end
      paths.each_with_index do |path, i|
        post path, params: { phone: E164_COACH, country: "EG", password: PASSWORD }, as: :json,
             headers: { "REMOTE_ADDR" => "10.0.3.#{i + 1}" }
        assert_failure :too_many_requests, "too many attempts"
      end
    end
  end
end
