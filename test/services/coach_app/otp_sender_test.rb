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

  test "console invite logs the invite text" do
    with_env("SMS_DRIVER" => nil) do
      log = capture_log { CoachApp::OtpSender.deliver_invite(PHONE, kind: :coach_invite, provider_name: "Acad") }
      assert_includes log, "[invite] coach_invite for #{PHONE}:"
      assert_includes log, "Acad invited you to coach on Tamareeno"
    end
  end

  test "twilio invite sends the invite text as an SMS" do
    http = ok_http
    with_env(TWILIO.merge("COACH_APP_IOS_URL" => "https://i", "COACH_APP_ANDROID_URL" => "https://a")) do
      capture_log do
        swap_method(Net::HTTP, :new, ->(*_a, **_k) { http }) do
          CoachApp::OtpSender.deliver_invite(PHONE, kind: :owner_ready, provider_name: "Nile")
        end
      end
    end
    body = URI.decode_www_form(http.requests.first.body).to_h["Body"].force_encoding("UTF-8")
    assert_includes body, "Your Tamareeno account for Nile is ready"
    assert_includes body, "Android: https://a"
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
    assert_equal "Tamareeno code: #{CODE}. Valid 5 minutes. رمز تمارينو: #{CODE}", form["Body"].force_encoding("UTF-8")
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

  WHATSAPP = {
    "SMS_DRIVER" => "whatsapp", "TWILIO_ACCOUNT_SID" => "ACtest", "TWILIO_AUTH_TOKEN" => "secret-token",
    "TWILIO_MESSAGING_SERVICE_SID" => nil, "TWILIO_FROM" => nil,
    "TWILIO_WHATSAPP_FROM" => "+15550001111",
    "TWILIO_WHATSAPP_CONTENT_SID_AR" => "HXar", "TWILIO_WHATSAPP_CONTENT_SID_EN" => "HXen",
    "TWILIO_WHATSAPP_INVITE_COACH_SID" => "HXcoach", "TWILIO_WHATSAPP_INVITE_OWNER_SID" => "HXowner",
    "COACH_APP_IOS_URL" => "https://apps.apple.com/x", "COACH_APP_ANDROID_URL" => "https://play.google.com/y"
  }.freeze

  test "whatsapp with every setting passes" do
    with_env(WHATSAPP) { CoachApp::OtpSender.validate_settings! }
  end

  test "whatsapp names each missing setting" do
    keys = %w[TWILIO_ACCOUNT_SID TWILIO_AUTH_TOKEN] + CoachApp::OtpSender::WHATSAPP_SETTINGS
    assert_equal 9, keys.size
    keys.each do |key|
      with_env(WHATSAPP.merge(key => nil)) do
        error = assert_raises(RuntimeError) { CoachApp::OtpSender.validate_settings! }
        assert_match(/#{key} must be set when SMS_DRIVER=whatsapp/, error.message)
      end
    end
  end

  test "a blank whatsapp setting counts as missing" do
    with_env(WHATSAPP.merge("COACH_APP_IOS_URL" => "  ")) do
      assert_match(/COACH_APP_IOS_URL/, assert_raises(RuntimeError) { CoachApp::OtpSender.validate_settings! }.message)
    end
  end

  test "whatsapp does not need the SMS sender" do
    with_env(WHATSAPP.merge("TWILIO_FROM" => nil, "TWILIO_MESSAGING_SERVICE_SID" => nil)) do
      CoachApp::OtpSender.validate_settings!
    end
  end

  test "production accepts whatsapp" do
    production = ActiveSupport::EnvironmentInquirer.new("production")
    original = Rails.method(:env)
    Rails.define_singleton_method(:env) { production }
    begin
      with_env(WHATSAPP) { CoachApp::OtpSender.validate_settings! }
    ensure
      Rails.define_singleton_method(:env, original)
    end
  end

  def send_whatsapp_code(http, lang: :none, env: {})
    with_env(WHATSAPP.merge(env)) do
      capture_log do
        swap_method(Net::HTTP, :new, ->(*_a, **_k) { http }) do
          lang == :none ? CoachApp::OtpSender.deliver(PHONE, CODE) : CoachApp::OtpSender.deliver(PHONE, CODE, lang)
        end
      end
    end
  end

  def form_of(http) = URI.decode_www_form(http.requests.first.body).to_h

  test "whatsapp sends the code template for the language" do
    http = ok_http
    log = send_whatsapp_code(http, lang: "en")
    req = http.requests.first
    assert_equal "/2010-04-01/Accounts/ACtest/Messages.json", req.path
    assert_equal "Basic #{["ACtest:secret-token"].pack("m0")}", req["Authorization"]
    form = form_of(http)
    assert_equal "whatsapp:#{PHONE}", form["To"]
    assert_equal "whatsapp:+15550001111", form["From"]
    assert_equal "HXen", form["ContentSid"]
    assert_equal({ "1" => CODE }, JSON.parse(form["ContentVariables"]))
    refute form.key?("Body")
    assert_includes log, "[whatsapp] sent sid=SM123 to=***567"
    refute_includes log, CODE
  end

  test "whatsapp defaults to the Arabic template" do
    http = ok_http
    send_whatsapp_code(http)
    assert_equal "HXar", form_of(http)["ContentSid"]
  end

  test "an unknown lang falls back to Arabic" do
    http = ok_http
    send_whatsapp_code(http, lang: "fr")
    assert_equal "HXar", form_of(http)["ContentSid"]
  end

  test "a whatsapp: prefix on the from number is not doubled" do
    http = ok_http
    send_whatsapp_code(http, env: { "TWILIO_WHATSAPP_FROM" => "whatsapp:+15550001111" })
    assert_equal "whatsapp:+15550001111", form_of(http)["From"]
  end

  test "padded template SIDs are stripped" do
    http = ok_http
    send_whatsapp_code(http, lang: "en", env: { "TWILIO_WHATSAPP_CONTENT_SID_EN" => " HXen " })
    assert_equal "HXen", form_of(http)["ContentSid"]
  end

  test "a whatsapp failure raises 502 and logs safely" do
    http = FakeHttp.new(response: response(Net::HTTPBadRequest, { code: 63016 }.to_json))
    log = with_env(WHATSAPP) do
      capture_log do
        error = assert_raises(ApiError) do
          swap_method(Net::HTTP, :new, ->(*_a, **_k) { http }) { CoachApp::OtpSender.deliver(PHONE, CODE) }
        end
        assert_equal 502, error.status
        assert_equal "could not send code", error.message
      end
    end
    assert_includes log, "[whatsapp] twilio failed status=400 code=63016 to=***567"
    [ CODE, "secret-token", PHONE ].each { |secret| refute_includes log, secret }
  end

  def send_whatsapp_invite(http, kind, name)
    with_env(WHATSAPP) do
      capture_log do
        swap_method(Net::HTTP, :new, ->(*_a, **_k) { http }) do
          CoachApp::OtpSender.deliver_invite(PHONE, kind: kind, provider_name: name)
        end
      end
    end
  end

  test "whatsapp invite posts the kind's template with the name and both links" do
    http = ok_http
    name = 'أكاديمية "النجوم" ⭐'
    log = send_whatsapp_invite(http, :coach_invite, name)
    form = form_of(http)
    assert_equal "whatsapp:#{PHONE}", form["To"]
    assert_equal "HXcoach", form["ContentSid"]
    assert_equal({ "1" => name, "2" => "https://apps.apple.com/x", "3" => "https://play.google.com/y" },
                 JSON.parse(form["ContentVariables"].force_encoding("UTF-8")))
    refute form.key?("Body")
    assert_includes log, "[whatsapp] sent sid=SM123 to=***567"
  end

  test "a provider name with line breaks or long gaps is squished for WhatsApp" do
    http = ok_http
    send_whatsapp_invite(http, :coach_invite, "  Stars\n\tAcademy     Giza ")
    assert_equal "Stars Academy Giza", JSON.parse(form_of(http)["ContentVariables"])["1"]
  end

  test "a dropped connection raises the same 502, not a 500" do
    [ EOFError.new, IOError.new, Net::HTTPBadResponse.new ].each do |error|
      http = FakeHttp.new(error: error)
      with_env(WHATSAPP) do
        capture_log do
          raised = assert_raises(ApiError, error.class.name) do
            swap_method(Net::HTTP, :new, ->(*_a, **_k) { http }) { CoachApp::OtpSender.deliver(PHONE, CODE) }
          end
          assert_equal 502, raised.status
        end
      end
    end
  end

  test "owner_ready uses the owner template" do
    http = ok_http
    send_whatsapp_invite(http, :owner_ready, "Nile")
    assert_equal "HXowner", form_of(http)["ContentSid"]
  end

  test "an unknown invite kind raises" do
    with_env(WHATSAPP) do
      assert_raises(ArgumentError) { CoachApp::OtpSender.deliver_invite(PHONE, kind: :party, provider_name: "X") }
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
        assert_match(/SMS_DRIVER must be akedly, meta, whatsapp or twilio/, assert_raises(RuntimeError) { CoachApp::OtpSender.validate_settings! }.message)
      end
      with_env(TWILIO) { CoachApp::OtpSender.validate_settings! }
    ensure
      Rails.define_singleton_method(:env, original)
    end
  end

  META = {
    "SMS_DRIVER" => "meta", "META_WHATSAPP_TOKEN" => " EAAtoken ", "META_WHATSAPP_PHONE_NUMBER_ID" => "999",
    "TWILIO_ACCOUNT_SID" => nil, "TWILIO_AUTH_TOKEN" => nil,
    "COACH_APP_IOS_URL" => "https://apps.apple.com/x", "COACH_APP_ANDROID_URL" => "https://play.google.com/y"
  }.freeze

  def with_meta(http, env = {}, &)
    with_env(META.merge(env)) { capture_log { swap_method(Net::HTTP, :new, ->(*_a, **_k) { http }, &) } }
  end

  def meta_body(http) = JSON.parse(http.requests.first.body)

  test "meta sends the code template straight to Meta, with the code on the copy button too" do
    http = ok_http
    log = with_meta(http) { CoachApp::OtpSender.deliver(PHONE, CODE, "en") }
    req = http.requests.first
    assert_equal "/v23.0/999/messages", req.path
    assert_equal "Bearer EAAtoken", req["Authorization"]
    body = meta_body(http)
    assert_equal [ "whatsapp", "201001234567", "coachna_code", "en" ], [ body["messaging_product"], body["to"], body.dig("template", "name"), body.dig("template", "language", "code") ]
    assert_equal [ CODE ], body.dig("template", "components", 0, "parameters").map { _1["text"] }
    assert_equal [ "button", "url", "0", CODE ], body.dig("template", "components", 1).values_at("type", "sub_type", "index").push(body.dig("template", "components", 1, "parameters", 0, "text"))
    refute_includes log, CODE
  end

  test "meta code is Arabic for an unknown language" do
    http = ok_http
    with_meta(http) { CoachApp::OtpSender.deliver(PHONE, CODE, "fr") }
    assert_equal "ar", meta_body(http).dig("template", "language", "code")
  end

  test "meta invite sends the kind's template in Arabic with the name and both links" do
    http = ok_http
    with_meta(http) { CoachApp::OtpSender.deliver_invite(PHONE, kind: :owner_ready, provider_name: "Nile\n  Swim") }
    body = meta_body(http)
    assert_equal [ "coachna_owner_ready", "ar" ], [ body.dig("template", "name"), body.dig("template", "language", "code") ]
    assert_equal [ "Nile Swim", "https://apps.apple.com/x", "https://play.google.com/y" ], body.dig("template", "components", 0, "parameters").map { _1["text"] }
    assert_equal 1, body.dig("template", "components").size
  end

  test "meta refusing or not answering is a 502, logged without the code, the token or the number" do
    http = FakeHttp.new(response: response(Net::HTTPBadRequest, { error: { code: 132001 } }.to_json))
    log = with_meta(http) { assert_equal 502, assert_raises(ApiError) { CoachApp::OtpSender.deliver(PHONE, CODE) }.status }
    assert_includes log, "[whatsapp] meta failed status=400 code=132001 to=***567"
    [ CODE, "EAAtoken", PHONE ].each { refute_includes log, _1 }
    gone = FakeHttp.new(error: Net::ReadTimeout.new)
    with_meta(gone) { assert_equal 502, assert_raises(ApiError) { CoachApp::OtpSender.deliver(PHONE, CODE) }.status }
  end

  test "meta needs its token, its number id and the app links, and no Twilio setting" do
    with_env(META) { assert_nil CoachApp::OtpSender.validate_settings! }
    %w[META_WHATSAPP_TOKEN META_WHATSAPP_PHONE_NUMBER_ID COACH_APP_IOS_URL].each do |name|
      with_env(META.merge(name => " ")) do
        assert_match(/#{name} must be set when SMS_DRIVER=meta/, assert_raises(RuntimeError) { CoachApp::OtpSender.validate_settings! }.message)
      end
    end
  end
end
