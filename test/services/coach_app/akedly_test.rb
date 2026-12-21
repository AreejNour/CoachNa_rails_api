require "test_helper"

# Codes delivered by Akedly: our code, our check; Akedly gets the person's address and hears every code typed.
class CoachApp::AkedlyTest < ActiveSupport::TestCase
  PHONE = "+201001234567"

  class FakeHttp
    attr_accessor :open_timeout, :read_timeout, :use_ssl
    attr_reader :requests

    def initialize(*answers) = (@answers, @requests = answers, [])

    def request(req)
      @requests << req
      answer = @answers.size > 1 ? @answers.shift : @answers.first
      raise answer if answer.is_a?(Exception)

      answer
    end
  end

  def answer(code, body)
    klass = Net::HTTPResponse::CODE_TO_OBJ.fetch(code.to_s)
    klass.new("1.1", code.to_s, "").tap { |res| res.define_singleton_method(:body) { body.to_json } }
  end

  SENT = { status: "success", data: { transactionReqID: "req-1", channels: [ "whatsapp" ] } }.freeze
  NO_PUZZLE = { status: "success", data: { challengeRequired: false } }.freeze
  PUZZLE = { status: "success",
             data: { challengeRequired: true, challenge: "ab12", difficulty: 2, challengeToken: "tok-1", algorithm: "sha256" } }.freeze
  ENV_AKEDLY = { "SMS_DRIVER" => "akedly", "AKEDLY_API_KEY" => " key123 ", "AKEDLY_PIPELINE_ID" => "pipe9" }.freeze

  def with_env(vars)
    old = vars.keys.to_h { |k| [ k, ENV[k] ] }
    vars.each { |k, v| ENV[k] = v }
    yield
  ensure
    old.each { |k, v| ENV[k] = v }
  end

  def capture_log
    io = StringIO.new
    logger = ActiveSupport::Logger.new(io)
    Rails.logger.broadcast_to(logger)
    yield
    io.string
  ensure
    Rails.logger.stop_broadcasting_to(logger)
  end

  def with_http(http, &) = with_env(ENV_AKEDLY) { swap_method(Net::HTTP, :new, ->(*_a, **_k) { http }, &) }
  def sent_body(http, index = 0) = JSON.parse(http.requests[index].body)

  test "our own code goes to Akedly with the language and the person's address, and its reference is kept with the code" do
    otp = CoachApp::Otp.create(PHONE)
    http = FakeHttp.new(answer(200, NO_PUZZLE), answer(200, SENT))
    Current.set(end_user_ip: "41.33.1.2") { with_http(http) { CoachApp::OtpSender.deliver(PHONE, otp[:code], "en") } }
    assert_equal "/api/v1.2/transactions/challenge?APIKey=key123&pipelineID=pipe9", http.requests.first.path
    req = http.requests.second
    assert_equal [ "/api/v1.2/transactions/send", "41.33.1.2" ], [ req.path, req["x-end-user-ip"] ]
    assert_equal({ "APIKey" => "key123", "pipelineID" => "pipe9", "verificationAddress" => { "phoneNumber" => PHONE },
                   "otpLanguage" => "en", "digits" => 6, "otp" => otp[:code] }, sent_body(http, 1))
    assert_equal "req-1", PhoneVerification.where(phone: PHONE).sole.provider_ref
  end

  test "Akedly's anti-bot puzzle (always on) is solved and the answer sent with the code" do
    http = FakeHttp.new(answer(200, PUZZLE), answer(200, SENT))
    Current.set(end_user_ip: "41.33.1.2") { with_http(http) { CoachApp::OtpSender.deliver(PHONE, "482913") } }
    assert_equal "41.33.1.2", http.requests.first["x-end-user-ip"]
    solution = sent_body(http, 1)["powSolution"]
    assert_equal "tok-1", solution["challengeToken"]
    assert Digest::SHA256.hexdigest("ab12:#{solution["nonce"]}").start_with?("00")
  end

  test "a puzzle too hard, or a Turnstile check, is a 502 without sending" do
    hard = { status: "success", data: PUZZLE[:data].merge(difficulty: 9) }
    robot = { status: "success", data: { challengeRequired: false, turnstile: { required: true } } }
    [ hard, robot ].each do |puzzle|
      http = FakeHttp.new(answer(200, puzzle), answer(200, SENT))
      with_http(http) { assert_raises(ApiError) { CoachApp::OtpSender.deliver(PHONE, "482913") } }
      assert_equal 1, http.requests.size
    end
  end

  test "every code typed is reported to Akedly, right or wrong; our check still decides" do
    otp = CoachApp::Otp.create(PHONE)
    PhoneVerification.where(phone: PHONE).update_all(provider_ref: "req-7")
    http = FakeHttp.new(answer(403, { status: "error", code: "INVALID_OTP" }), answer(200, { status: "success" }))
    with_http(http) do
      assert_equal "invalid code", assert_raises(ApiError) { CoachApp::Otp.check_code(PHONE, "000000") }.message
      assert_nil CoachApp::Otp.check_code(PHONE, otp[:code])
    end
    assert_equal [ { "transactionReqID" => "req-7", "otp" => "000000" }, { "transactionReqID" => "req-7", "otp" => otp[:code] } ],
                 [ sent_body(http, 0), sent_body(http, 1) ]
    assert_equal "/api/v1.2/transactions/verify", http.requests.first.path
  end

  test "Akedly not answering a report changes nothing; a code sent another way is never reported" do
    otp = CoachApp::Otp.create(PHONE)
    PhoneVerification.where(phone: PHONE).update_all(provider_ref: "req-8")
    with_http(FakeHttp.new(Net::ReadTimeout.new)) { assert_nil CoachApp::Otp.check_code(PHONE, otp[:code]) }
    PhoneVerification.where(phone: PHONE).update_all(provider_ref: nil)
    http = FakeHttp.new(answer(200, {}))
    with_http(http) { CoachApp::Otp.check_code(PHONE, otp[:code]) }
    assert_empty http.requests
  end

  test "a refusal or no answer is a 502, logged without the code, the key or the number" do
    log = capture_log do
      with_http(FakeHttp.new(answer(200, NO_PUZZLE), answer(400, { status: "error", code: "INVALID_PHONE" }))) do
        assert_equal 502, assert_raises(ApiError) { CoachApp::OtpSender.deliver(PHONE, "482913") }.status
      end
      with_http(FakeHttp.new(Net::OpenTimeout.new)) { assert_raises(ApiError) { CoachApp::OtpSender.deliver(PHONE, "482913") } }
    end
    assert_includes log, "[otp] akedly failed status=400 code=INVALID_PHONE to=***567"
    [ "482913", "key123", PHONE ].each { refute_includes log, _1 }
  end

  test "it needs the key and the integration id; invites go to the log" do
    with_env(ENV_AKEDLY) { assert_nil CoachApp::OtpSender.validate_settings! }
    with_env(ENV_AKEDLY.merge("AKEDLY_PIPELINE_ID" => "")) do
      assert_match(/AKEDLY_PIPELINE_ID must be set/, assert_raises(RuntimeError) { CoachApp::OtpSender.validate_settings! }.message)
    end
    http = FakeHttp.new(answer(200, {}))
    log = capture_log { with_http(http) { CoachApp::OtpSender.deliver_invite(PHONE, kind: :coach_invite, provider_name: "Nile") } }
    assert_empty http.requests
    assert_includes log, "[invite] coach_invite"
  end
end
