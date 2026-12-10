require "test_helper"

class CoachApp::OtpSenderTest < ActiveSupport::TestCase
  PHONE = "+201001234567"
  CODE = "482913"

  class FakeHttp
    attr_accessor :open_timeout, :read_timeout, :use_ssl
    attr_reader :requests

    def initialize(response: nil, error: nil)
      @response = response
      @error = error
      @requests = []
    end

    def request(req)
      @requests << req
      raise @error if @error
      @response
    end
  end

  def response(klass, body)
    klass.new("1.1", { Net::HTTPCreated => "201", Net::HTTPBadRequest => "400", Net::HTTPBadGateway => "502" }.fetch(klass), "").tap do |res|
      res.define_singleton_method(:body) { body }
    end
  end

  def with_env(vars)
    old = vars.keys.to_h { |k| [k, ENV[k]] }
    vars.each { |k, v| ENV[k] = v }
    yield
  ensure
    old.each { |k, v| ENV[k] = v }
  end

  TWILIO = {
    "SMS_DRIVER" => "twilio", "TWILIO_ACCOUNT_SID" => "ACtest", "TWILIO_AUTH_TOKEN" => "secret-token",
    "TWILIO_MESSAGING_SERVICE_SID" => nil, "TWILIO_FROM" => "+15005550006", "OTP_TTL_SECONDS" => "300"
  }.freeze

  def capture_log
    io = StringIO.new
    logger = ActiveSupport::Logger.new(io)
    Rails.logger.broadcast_to(logger)
    yield
    io.string
  ensure
    Rails.logger.stop_broadcasting_to(logger)
  end

  def deliver_with(http, env = {})
    capture_log { run_with(http, env) }
  end

  def ok_http
    FakeHttp.new(response: response(Net::HTTPCreated, { sid: "SM123" }.to_json))
  end

  test "console driver by default logs the code and makes no request" do
    with_env("SMS_DRIVER" => nil) do
      log = capture_log { CoachApp::OtpSender.deliver(PHONE, CODE) }
      assert_includes log, "[otp] code for #{PHONE}: #{CODE}"
    end
  end

  test "deliver_text on the console driver logs the text" do
    with_env("SMS_DRIVER" => nil) do
      log = capture_log { CoachApp::OtpSender.deliver_text(PHONE, "hello Acad") }
      assert_includes log, "[sms] text for #{PHONE}: hello Acad"
    end
  end

  test "twilio posts form body with basic auth, From, UTF-8 Arabic text and a 10 s timeout" do
    http = ok_http
    log = deliver_with(http)

    req = http.requests.first
    assert_equal "/2010-04-01/Accounts/ACtest/Messages.json", req.path
    assert_equal "Basic #{["ACtest:secret-token"].pack("m0")}", req["Authorization"]
    form = URI.decode_www_form(req.body).to_h
    assert_equal PHONE, form["To"]
    assert_equal "+15005550006", form["From"]
    assert_nil form["MessagingServiceSid"]
    assert_equal "CoachNa code: #{CODE}. Valid 5 minutes. رمز CoachNa: #{CODE}", form["Body"].force_encoding("UTF-8")
    assert_includes req.body, "%D8%B1%D9%85%D8%B2"
    assert_equal 10, http.open_timeout
    assert_equal 10, http.read_timeout
    assert http.use_ssl
    assert_includes log, "[sms] sent sid=SM123 to=***567"
    refute_includes log, CODE
  end

  test "minutes come from the OTP TTL" do
    http = ok_http
    deliver_with(http, "OTP_TTL_SECONDS" => "600")
    assert_includes URI.decode_www_form(http.requests.first.body).to_h["Body"], "Valid 10 minutes"
  end

  test "messaging service sid wins over from" do
    http = ok_http
    deliver_with(http, "TWILIO_MESSAGING_SERVICE_SID" => "MG999")
    form = URI.decode_www_form(http.requests.first.body).to_h
    assert_equal "MG999", form["MessagingServiceSid"]
    assert_nil form["From"]
  end

  test "a non-2xx response raises ApiError 502 and logs safely" do
    http = FakeHttp.new(response: response(Net::HTTPBadRequest, { code: 21608, message: "unverified" }.to_json))
    log = capture_log do
      error = assert_raises(ApiError) { run_with(http) }
      assert_equal 502, error.status
      assert_equal "could not send code", error.message
    end
    assert_includes log, "[sms] twilio failed status=400 code=21608 to=***567"
    refute_includes log, CODE
    refute_includes log, "secret-token"
    refute_includes log, PHONE
  end

  test "a timeout raises the same error and logs safely" do
    http = FakeHttp.new(error: Net::ReadTimeout.new)
    log = capture_log do
      error = assert_raises(ApiError) { run_with(http) }
      assert_equal "could not send code", error.message
    end
    assert_includes log, "[sms] twilio failed status=timeout code=- to=***567"
    refute_includes log, PHONE
  end

  test "a non-JSON error body still raises the same error" do
    http = FakeHttp.new(response: response(Net::HTTPBadGateway, "<html>"))
    log = capture_log { assert_raises(ApiError) { run_with(http) } }
    assert_includes log, "[sms] twilio failed status=502 code=- to=***567"
  end

  test "settings check names the missing setting" do
    with_env(TWILIO.merge("TWILIO_ACCOUNT_SID" => nil)) do
      assert_match(/TWILIO_ACCOUNT_SID/, assert_raises(RuntimeError) { CoachApp::OtpSender.validate_settings! }.message)
    end
    with_env(TWILIO.merge("TWILIO_AUTH_TOKEN" => "")) do
      assert_match(/TWILIO_AUTH_TOKEN/, assert_raises(RuntimeError) { CoachApp::OtpSender.validate_settings! }.message)
    end
    with_env(TWILIO.merge("TWILIO_FROM" => nil)) do
      assert_match(/TWILIO_MESSAGING_SERVICE_SID or TWILIO_FROM/, assert_raises(RuntimeError) { CoachApp::OtpSender.validate_settings! }.message)
    end
    with_env(TWILIO) { CoachApp::OtpSender.validate_settings! }
    with_env("SMS_DRIVER" => nil, "TWILIO_ACCOUNT_SID" => nil) { CoachApp::OtpSender.validate_settings! }
  end

  test "an unknown driver is rejected" do
    with_env("SMS_DRIVER" => "carrier-pigeon") do
      assert_raises(RuntimeError) { CoachApp::OtpSender.validate_settings! }
    end
  end

  private

  def run_with(http, env = {})
    with_env(TWILIO.merge(env)) do
      swap_method(Net::HTTP, :new, ->(*_a, **_k) { http }) { CoachApp::OtpSender.deliver(PHONE, CODE) }
    end
  end

  test "production refuses to boot on the console driver but accepts twilio" do
    production = ActiveSupport::EnvironmentInquirer.new("production")
    original = Rails.method(:env)
    Rails.define_singleton_method(:env) { production }
    begin
      with_env("SMS_DRIVER" => nil) do
        assert_match(/SMS_DRIVER must be twilio/, assert_raises(RuntimeError) { CoachApp::OtpSender.validate_settings! }.message)
      end
      with_env(TWILIO) { CoachApp::OtpSender.validate_settings! }
    ensure
      Rails.define_singleton_method(:env, original)
    end
  end

end
