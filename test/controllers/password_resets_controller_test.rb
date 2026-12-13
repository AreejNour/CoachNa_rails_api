require "test_helper"

class PasswordResetsControllerTest < ActionDispatch::IntegrationTest
  COACH_PHONE    = "+201055500011"
  OWNER_PHONE    = "+201055500012"
  ACADEMY_COACH  = "+201055500013"
  UNKNOWN        = "+201055500099"
  OLD            = "old-password"
  NEW            = "brand-new-1"

  setup do
    @coach = Coach.create!(phone: COACH_PHONE, password_hash: CoachApp::Password.digest(OLD), full_name: "C",
                           email: "c-reset@example.com")
    @provider = Provider.create!(name: "Academy", kind: "academy", status: "approved")
    @owner = GymUser.create!(provider: @provider, name: "Owner", phone: OWNER_PHONE, is_owner: true,
                             status: "active", password_hash: CoachApp::Password.digest(OLD))
    @member = GymUser.create!(provider: @provider, name: "Member", phone: ACADEMY_COACH, status: "active",
                              password_hash: CoachApp::Password.digest(OLD))
    @sent = []
    @sender = ->(phone, code, lang = "ar") { @sent << [ phone, code, lang ] }
  end

  def with_sender(&block) = swap_method(CoachApp::OtpSender, :deliver, @sender, &block)

  def with_cache(&block)
    store = ActiveSupport::Cache::MemoryStore.new
    swap_method(Rails, :cache, -> { store }, &block)
  end

  def ask(phone, extra = {}, headers = {})
    post "/auth/password-reset/request", params: { phone: phone, country: "EG", lang: "en" }.merge(extra),
                                         as: :json, headers: headers
  end

  def confirm(phone, code, password = NEW, headers = {})
    post "/auth/password-reset/confirm", params: { phone: phone, country: "EG", code: code, newPassword: password },
                                         as: :json, headers: headers
  end

  def data = response.parsed_body["data"]
  def local(e164) = e164.sub("+20", "0")

  def assert_failure(status, message)
    assert_response status
    assert_equal({ "success" => false, "error" => message }, response.parsed_body)
  end

  def code_for(phone)
    with_sender { ask(local(phone)) }
    assert_response :ok
    data["devCode"]
  end

  def verifies?(record, plain) = CoachApp::Password.verify(plain, record.reload.password_hash)

  test "request answers expiresInSeconds and devCode and sends the code by WhatsApp" do
    with_sender { ask(local(COACH_PHONE)) }

    assert_response :ok
    assert_equal 300, data["expiresInSeconds"]
    assert_match(/\A\d{6}\z/, data["devCode"])
    assert_equal [ [ COACH_PHONE, data["devCode"], "en" ] ], @sent
  end

  test "an unknown number gets the same answer, a code row, and no message" do
    with_sender { ask(local(UNKNOWN)) }

    assert_response :ok
    assert_equal %w[devCode expiresInSeconds], data.keys.sort
    assert_equal 1, PhoneVerification.where(phone: UNKNOWN, purpose: "reset_password").count
    assert_empty @sent
  end

  test "known and unknown numbers give identical bodies and statuses for request, cooldown and wrong code" do
    results = [ COACH_PHONE, UNKNOWN ].map do |phone|
      first = with_sender { ask(local(phone)); [ response.status, response.parsed_body.keys.sort ] }
      cooldown = with_sender { ask(local(phone)); [ response.status, response.parsed_body ] }
      wrong = confirm(local(phone), "000000").then { [ response.status, response.parsed_body ] }
      [ first, cooldown, wrong ]
    end

    assert_equal results[0], results[1]
    assert_equal [ 429, { "success" => false, "error" => "otp cooldown, try again shortly" } ], results[0][1]
  end

  test "the hourly limit answers the same for an unknown number" do
    [ COACH_PHONE, UNKNOWN ].each do |phone|
      4.times { PhoneVerification.create!(phone: phone, account_type: "coach_app", purpose: "reset_password",
                                          code_hash: "x", expires_at: 1.minute.from_now, created_at: 5.minutes.ago) }
      PhoneVerification.create!(phone: phone, account_type: "coach_app", purpose: "reset_password",
                                code_hash: "x", expires_at: 1.minute.from_now, created_at: 2.minutes.ago)
      with_sender { ask(local(phone)) }
      assert_failure 429, "too many otp requests, try again later"
    end
  end

  test "bad input is 400 before anything is created" do
    ask("abc")
    assert_failure 400, "invalid phone"
    post "/auth/password-reset/request", params: { country: "EG" }, as: :json
    assert_failure 400, "validation failed"
    assert_equal 0, PhoneVerification.where(purpose: "reset_password").count
  end

  test "a failed send answers the same and the code is not logged" do
    failing = ->(*) { raise ApiError.new(502, "could not send code") }
    lines = StringIO.new
    old_logger = Rails.logger
    Rails.logger = Logger.new(lines)
    swap_method(CoachApp::OtpSender, :deliver, failing) { ask(local(COACH_PHONE)) }
    Rails.logger = old_logger

    assert_response :ok
    assert_equal %w[devCode expiresInSeconds], data.keys.sort
    assert_no_match(/#{data["devCode"]}/, lines.string)
    assert_no_match(/\+201055500011|01055500011/, lines.string)
  end

  test "confirm resets a coach's password and signs in like /auth/login" do
    old_refresh = CoachApp::RefreshTokens.issue(@coach.id)
    code = code_for(COACH_PHONE)

    confirm(local(COACH_PHONE), code)

    assert_response :ok
    assert_equal "coach", data["type"]
    assert_equal @coach.id, data["coach"]["id"]
    assert data["accessToken"].present? && data["refreshToken"].present?
    assert verifies?(@coach, NEW)
    assert_nil CoachRefreshToken.find_by(token: Digest::SHA256.hexdigest(old_refresh))
    assert_equal 1, CoachRefreshToken.where(coach_id: @coach.id).count

    post "/auth/login", params: { phone: local(COACH_PHONE), country: "EG", password: OLD }, as: :json
    assert_response :unauthorized
    post "/auth/login", params: { phone: local(COACH_PHONE), country: "EG", password: NEW }, as: :json
    assert_response :ok
  end

  test "the body matches /auth/login's keys for a coach and a provider" do
    code = code_for(OWNER_PHONE)
    confirm(local(OWNER_PHONE), code)
    reset_keys = data.keys.sort
    post "/auth/login", params: { phone: local(OWNER_PHONE), country: "EG", password: NEW }, as: :json

    assert_equal "provider", data["type"]
    assert_equal data.keys.sort, reset_keys
  end

  test "confirm resets an owner and ends their sessions" do
    old_refresh = ProviderApp::RefreshTokens.issue(@owner.id)
    code = code_for(OWNER_PHONE)

    confirm(local(OWNER_PHONE), code)

    assert_response :ok
    assert_equal "provider", data["type"]
    assert_equal @owner.id, data["user"]["id"]
    assert verifies?(@owner, NEW)
    assert_nil ProviderRefreshToken.find_by(token: Digest::SHA256.hexdigest(old_refresh))
    post "/provider/auth/refresh", params: { refreshToken: old_refresh }, as: :json
    assert_response :unauthorized
  end

  test "an active academy coach can reset" do
    code = code_for(ACADEMY_COACH)
    confirm(local(ACADEMY_COACH), code)

    assert_response :ok
    assert verifies?(@member, NEW)
  end

  test "a phone with both a nutrition coach and a provider account resets both and answers as a coach" do
    @member.update!(phone: COACH_PHONE)
    code = code_for(COACH_PHONE)

    confirm(local(COACH_PHONE), code)

    assert_response :ok
    assert_equal "coach", data["type"]
    assert verifies?(@coach, NEW)
    assert verifies?(@member, NEW)
  end

  test "an invited coach without a password is not eligible: no message, and a code is refused" do
    @member.update!(status: "invited", password_hash: "")
    with_sender { ask(local(ACADEMY_COACH)) }
    assert_response :ok
    assert_empty @sent
    code = data["devCode"]

    confirm(local(ACADEMY_COACH), code)

    assert_failure 400, "otp expired"
    assert_equal "", @member.reload.password_hash
    assert_equal "invited", @member.status
  end

  test "a removed coach is not eligible" do
    @member.update!(status: "removed")
    code = code_for(ACADEMY_COACH)
    assert_empty @sent

    confirm(local(ACADEMY_COACH), code)

    assert_failure 400, "otp expired"
  end

  test "a blocked academy's coach is told the academy is not available, after the reset" do
    @provider.update!(status: "suspended")
    code = code_for(ACADEMY_COACH)

    confirm(local(ACADEMY_COACH), code)

    assert_failure 403, "academy not available"
    assert verifies?(@member, NEW)
  end

  test "an invalid new password is refused without using up the code" do
    code = code_for(COACH_PHONE)

    confirm(local(COACH_PHONE), code, "short")
    assert_failure 400, "validation failed"
    confirm(local(COACH_PHONE), code, "x" * 73)
    assert_failure 400, "password too long"
    assert_equal 0, PhoneVerification.where(phone: COACH_PHONE).sum(:attempts)

    confirm(local(COACH_PHONE), code, NEW)
    assert_response :ok
  end

  test "a wrong code counts an attempt and five spend the code" do
    code = code_for(COACH_PHONE)
    wrong = code == "111111" ? "222222" : "111111"

    4.times do
      confirm(local(COACH_PHONE), wrong)
      assert_failure 400, "invalid code" if response.parsed_body["error"] == "invalid code"
    end
    confirm(local(COACH_PHONE), wrong)
    assert_failure 400, "too many attempts"
    confirm(local(COACH_PHONE), code)
    assert_failure 400, "too many attempts"
    assert verifies?(@coach, OLD)
  end

  test "a code is used once" do
    code = code_for(COACH_PHONE)
    confirm(local(COACH_PHONE), code)
    assert_response :ok

    confirm(local(COACH_PHONE), code, "another-pass-1")
    assert_failure 400, "otp expired"
    assert verifies?(@coach, NEW)
  end

  test "an expired code is refused" do
    code = code_for(COACH_PHONE)
    PhoneVerification.update_all(expires_at: 1.minute.ago)

    confirm(local(COACH_PHONE), code)

    assert_failure 400, "otp expired"
  end

  test "a sign-up or activation code is refused by reset, and a reset code by sign-up" do
    signup = CoachApp::Otp.create(COACH_PHONE)[:code]
    provider_code = ProviderApp::Otp.create(COACH_PHONE)[:code]
    [ signup, provider_code ].each do |code|
      confirm(local(COACH_PHONE), code)
      assert_failure 400, "otp expired"
    end

    reset = code_for(COACH_PHONE)
    assert_raises(ApiError) { CoachApp::Otp.check_code(COACH_PHONE, reset) }
    assert_raises(ApiError) { ProviderApp::Otp.check_code(COACH_PHONE, reset) }
    assert verifies?(@coach, OLD)
  end

  test "Arabic digits and spaces in the code are accepted" do
    code = code_for(COACH_PHONE)
    typed = "#{code[0, 3]} #{code[3, 3]}".tr("0123456789", "٠١٢٣٤٥٦٧٨٩")

    confirm(local(COACH_PHONE), typed)

    assert_response :ok
  end

  test "a non-string code is a 400" do
    post "/auth/password-reset/confirm", params: { phone: local(COACH_PHONE), country: "EG", code: 123456,
                                                   newPassword: NEW }, as: :json
    assert_failure 400, "validation failed"
  end

  test "confirm clears the sign-in limit for that phone" do
    with_cache do
      10.times { |i| post "/auth/login", params: { phone: local(COACH_PHONE), country: "EG", password: "bad" },
                                         as: :json, headers: { "REMOTE_ADDR" => "10.1.0.#{i + 1}" } }
      post "/auth/login", params: { phone: local(COACH_PHONE), country: "EG", password: OLD }, as: :json
      assert_failure :too_many_requests, "too many attempts"

      code = code_for(COACH_PHONE)
      confirm(local(COACH_PHONE), code)
      assert_response :ok

      post "/auth/login", params: { phone: local(COACH_PHONE), country: "EG", password: NEW }, as: :json,
           headers: { "REMOTE_ADDR" => "10.1.5.5" }
      assert_response :ok
    end
  end

  test "the 21st request from one IP in 15 minutes is throttled, known or unknown" do
    with_cache do
      with_sender do
        20.times { |i| ask("0105551#{1000 + i}") }
        assert_response :ok
        ask(local(COACH_PHONE))
        assert_failure :too_many_requests, "too many attempts"
      end
    end
  end

  test "confirm is throttled per IP too, and a throttle answers the same for any number" do
    with_cache do
      20.times { |i| confirm(local(i.even? ? COACH_PHONE : UNKNOWN), "000000") }
      confirm(local(COACH_PHONE), "000000")
      assert_failure :too_many_requests, "too many attempts"
      confirm(local(UNKNOWN), "000000")
      assert_failure :too_many_requests, "too many attempts"
    end
  end

  # --- by email

  def ask_email(email)
    post "/auth/password-reset/request", params: { email: email, lang: "en" }, as: :json
  end

  def confirm_email(email, code, password = NEW)
    post "/auth/password-reset/confirm", params: { email: email, code: code, newPassword: password }, as: :json
  end

  def emails = OutboxMessage.where(kind: "email").order(:created_at).map(&:payload)

  def email_code(email)
    ask_email(email)
    assert_response :ok
    data["devCode"]
  end

  test "a coach gets the code by email, in any letter case, and signs in with the new password" do
    old_refresh = CoachApp::RefreshTokens.issue(@coach.id)
    code = with_sender { email_code("  C-Reset@Example.com ") }

    assert_empty @sent
    assert_equal [ { "to" => "c-reset@example.com", "template" => "password_reset_code", "data" => { "code" => code } } ], emails
    confirm_email("c-reset@example.com", code)
    assert_response :ok
    assert_equal "coach", data["type"]
    assert verifies?(@coach, NEW)
    assert_nil CoachRefreshToken.find_by(token: Digest::SHA256.hexdigest(old_refresh))

    confirm_email("c-reset@example.com", code, "another-one-1")
    assert_failure 400, "otp expired"
  end

  test "an owner and an academy coach reset by email; one email on both kinds resets both" do
    @owner.update!(email: "owner-reset@example.com")
    @member.update!(email: "c-reset@example.com")

    confirm_email("owner-reset@example.com", email_code("owner-reset@example.com"))
    assert_response :ok
    assert_equal @owner.id, data["user"]["id"]

    confirm_email("c-reset@example.com", email_code("c-reset@example.com"))
    assert_equal "coach", data["type"]
    assert verifies?(@coach, NEW)
    assert verifies?(@member, NEW)
  end

  test "an unknown, removed or invited account's email answers the same and sends nothing" do
    @member.update!(email: "member-reset@example.com", status: "removed")
    results = [ "c-reset@example.com", "nobody@example.com", "member-reset@example.com" ].map do |email|
      ask_email(email)
      first = [ response.status, response.parsed_body["data"].keys.sort ]
      ask_email(email)
      cooldown = [ response.status, response.parsed_body ]
      confirm_email(email, "000000")
      [ first, cooldown, [ response.status, response.parsed_body ] ]
    end
    assert_equal 1, results.uniq.size
    assert_equal [ "c-reset@example.com" ], emails.map { _1["to"] }
  end

  test "a code sent to the old email stops working once the email changes" do
    code = email_code("c-reset@example.com")
    @coach.update!(email: "moved@example.com")

    [ "c-reset@example.com", "moved@example.com" ].each do |email|
      confirm_email(email, code)
      assert_failure 400, "otp expired"
    end
    assert verifies?(@coach, OLD)
  end

  test "phone and email codes are not interchangeable, and a bad email is a 400" do
    by_phone = code_for(COACH_PHONE)
    by_email = email_code("c-reset@example.com")
    unless by_phone == by_email
      confirm_email("c-reset@example.com", by_phone)
      assert_failure 400, "invalid code"
      confirm(local(COACH_PHONE), by_email)
      assert_failure 400, "invalid code"
    end

    [ "nope", "", 5, [ "a@b.co" ], { "x" => "a@b.co" } ].each do |email|
      ask_email(email)
      assert_failure 400, "validation failed"
    end
  end

  test "five wrong email codes spend the code, and a reset by email clears the sign-in limit" do
    with_cache do
      code = email_code("c-reset@example.com")
      wrong = code == "111111" ? "222222" : "111111"
      5.times { confirm_email("c-reset@example.com", wrong) }
      confirm_email("c-reset@example.com", code)
      assert_failure 400, "too many attempts"

      PhoneVerification.update_all(created_at: 2.minutes.ago)
      10.times { |i| post "/auth/login", params: { phone: local(COACH_PHONE), country: "EG", password: "bad" },
                                         as: :json, headers: { "REMOTE_ADDR" => "10.2.0.#{i + 1}" } }
      confirm_email("c-reset@example.com", email_code("c-reset@example.com"))
      assert_response :ok
      post "/auth/login", params: { phone: local(COACH_PHONE), country: "EG", password: NEW }, as: :json,
           headers: { "REMOTE_ADDR" => "10.2.5.5" }
      assert_response :ok
    end
  end
end
