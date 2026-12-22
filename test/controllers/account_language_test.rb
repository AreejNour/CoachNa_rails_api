require "test_helper"

# Task 20: the app language saved on a staff account. Nutrition coaches and gym staff are frozen: nothing is
# saved for them and nothing fails. On sign-in routes a missing or invalid language is ignored.
class AccountLanguageTest < ActionDispatch::IntegrationTest
  HASH     = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze
  PASSWORD = "Demo@12345".freeze
  OWNER    = "+201066600001".freeze
  GYM      = "+201066600002".freeze
  COACH    = "+201066600003".freeze
  INVITED  = "+201066600004".freeze

  setup do
    @academy = give_sports(Provider.create!(name: "Lang Academy", kind: "academy", status: "approved"), "swimming")
    Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: OWNER, is_owner: true, status: "active",
                             password_hash: CoachApp::Password.digest(PASSWORD))
    @gym = Provider.create!(name: "Lang Gym", kind: "gym", status: "approved")
    Branch.create!(provider: @gym, name: "Gym", status: "active")
    @gym_member = GymUser.create!(provider: @gym, name: "Gym Owner", phone: GYM, is_owner: true, status: "active",
                                  password_hash: CoachApp::Password.digest(PASSWORD))
    @nutrition = Coach.create!(phone: COACH, password_hash: CoachApp::Password.digest(PASSWORD), full_name: "Nutri",
                               email: "lang-nutri@example.com")
  end

  def data = response.parsed_body["data"]
  def local(e164) = e164.sub("+20", "0")
  def language_of(user) = user.reload.language
  def auth(user) = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(user.id)}" }

  def put_language(user, value)
    put "/provider/me/language", params: { language: value }, headers: auth(user), as: :json
  end

  def login(phone, **extra)
    post "/auth/login", params: { phone: local(phone), country: "EG", password: PASSWORD }.merge(extra), as: :json
  end

  # --- PUT /provider/me/language

  test "PUT saves ar and en for staff of an academy" do
    put_language(@owner, "en")
    assert_response :ok
    assert_equal({ "language" => "en" }, data)
    assert_equal "en", language_of(@owner)
    put_language(@owner, "ar")
    assert_equal "ar", language_of(@owner)
  end

  test "PUT refuses anything but ar or en with 400 and saves nothing" do
    @owner.update_columns(language: "ar")
    [ "fr", "", nil, "EN", 5 ].each do |value|
      put_language(@owner, value)
      assert_response :bad_request, value.inspect
    end
    assert_equal "ar", language_of(@owner)
  end

  test "PUT needs a signed-in member" do
    put "/provider/me/language", params: { language: "en" }, as: :json
    assert_response :unauthorized
  end

  test "PUT for a gym member succeeds and saves nothing" do
    put_language(@gym_member, "en")
    assert_response :ok
    assert_nil language_of(@gym_member)
  end

  # --- /auth/login

  test "login saves the language for a provider member" do
    login(OWNER, language: "en")
    assert_response :ok
    assert_equal "provider", data["type"]
    assert_equal "en", language_of(@owner)
  end

  test "a failing save still lets the login succeed" do
    swap_method(AccountLanguage, :write!, ->(*) { raise ActiveRecord::StatementInvalid, "boom" }) do
      login(OWNER, language: "en")
    end
    assert_response :ok
    assert_equal "provider", data["type"]
    assert_nil language_of(@owner)
  end

  test "login ignores a missing or invalid language and still signs in" do
    @owner.update_columns(language: "ar")
    [ {}, { language: "fr" }, { language: 3 }, { language: nil } ].each do |extra|
      login(OWNER, **extra)
      assert_response :ok
    end
    assert_equal "ar", language_of(@owner)
  end

  test "login of a gym member saves nothing and succeeds" do
    login(GYM, language: "en")
    assert_response :ok
    assert_nil language_of(@gym_member)
  end

  test "login of a nutrition coach saves nothing and succeeds" do
    login(COACH, language: "en")
    assert_response :ok
    assert_equal "coach", data["type"]
    assert_not @nutrition.class.column_names.include?("language")
  end

  # --- /auth/password-reset/confirm

  def reset_code(phone)
    store = ActiveSupport::Cache::MemoryStore.new
    swap_method(Rails, :cache, -> { store }) do
      swap_method(CoachApp::OtpSender, :deliver, ->(*) { }) do
        post "/auth/password-reset/request", params: { phone: local(phone), country: "EG" }, as: :json
      end
    end
    data["devCode"]
  end

  def confirm_reset(phone, **extra)
    code = reset_code(phone)
    store = ActiveSupport::Cache::MemoryStore.new
    swap_method(Rails, :cache, -> { store }) do
      post "/auth/password-reset/confirm",
           params: { phone: local(phone), country: "EG", code: code, newPassword: "brand-new-1" }.merge(extra), as: :json
    end
  end

  test "password reset saves the language for a provider member" do
    confirm_reset(OWNER, language: "en")
    assert_response :ok
    assert_equal "en", language_of(@owner)
  end

  test "password reset ignores an invalid language and still works" do
    @owner.update_columns(language: "ar")
    confirm_reset(OWNER, language: "xx")
    assert_response :ok
    assert_equal "ar", language_of(@owner)
  end

  test "password reset of a gym member saves nothing" do
    confirm_reset(GYM, language: "en")
    assert_response :ok
    assert_nil language_of(@gym_member)
  end

  # --- /provider/auth/activate

  test "activate saves the language, and ignores an invalid one" do
    invited = GymUser.create!(provider: @academy, name: "Sara", phone: INVITED, status: "invited")
    PhoneVerification.create!(phone: INVITED, account_type: "provider", code_hash: Digest::SHA256.hexdigest("123456"),
                              expires_at: 5.minutes.from_now)
    post "/provider/auth/activate", params: { phone: local(INVITED), country: "EG", code: "123456", password: PASSWORD,
                                              language: "en" }, as: :json
    assert_response :ok
    assert_equal "en", language_of(invited)

    other = GymUser.create!(provider: @academy, name: "Omar", phone: "+201066600005", status: "invited")
    PhoneVerification.create!(phone: other.phone, account_type: "provider", code_hash: Digest::SHA256.hexdigest("123456"),
                              expires_at: 5.minutes.from_now)
    post "/provider/auth/activate", params: { phone: local(other.phone), country: "EG", code: "123456", password: PASSWORD,
                                              language: "zz" }, as: :json
    assert_response :ok
    assert_nil language_of(other)
  end

  # --- /provider/auth/signup/verify

  def signup(language:)
    phone = "+201066600006"
    PhoneVerification.create!(phone: phone, account_type: "provider", code_hash: Digest::SHA256.hexdigest("123456"),
                              expires_at: 5.minutes.from_now)
    post "/provider/auth/signup/verify", as: :json, params: {
      phone: local(phone), country: "EG", code: "123456", password: PASSWORD, name: "New Place", kind: "academy",
      ownerName: "New Owner", language: language
    }
    GymUser.find_by(phone: phone)
  end

  test "signup verify saves the language" do
    assert_equal "en", signup(language: "en").language
    assert_response :created
  end

  test "signup verify ignores an invalid language" do
    assert_nil signup(language: "klingon").language
    assert_response :created
  end
end
