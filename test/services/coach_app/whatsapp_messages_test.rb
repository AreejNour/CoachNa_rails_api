require "test_helper"

class CoachApp::WhatsappMessagesTest < ActiveSupport::TestCase
  PHONE = "+201001234567"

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

  # Codes with Akedly, the other WhatsApp messages through Meta.
  SPLIT = {
    "SMS_DRIVER" => "akedly", "AKEDLY_API_KEY" => "k", "AKEDLY_PIPELINE_ID" => "p",
    "WHATSAPP_DRIVER" => "meta", "META_WHATSAPP_TOKEN" => " EAAtoken ", "META_WHATSAPP_PHONE_NUMBER_ID" => "999"
  }.freeze

  def response(klass, body)
    klass.new("1.1", { Net::HTTPOK => "200", Net::HTTPBadRequest => "400" }.fetch(klass), "").tap do |res|
      res.define_singleton_method(:body) { body }
    end
  end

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

  def sending(http, env = SPLIT, &)
    result = nil
    log = with_env(env) { capture_log { swap_method(Net::HTTP, :new, ->(*_a, **_k) { http }) { result = yield } } }
    [ result, log ]
  end

  def send_invite = CoachApp::WhatsappMessages.send_template(PHONE, name: "coachna_coach_invite", lang: "ar", params: [ "Nile\n Swim", "https://a", "https://b" ])

  test "sends the template through Meta while codes stay with Akedly" do
    http = FakeHttp.new(response: response(Net::HTTPOK, { messages: [ { id: "wamid.1" } ] }.to_json))
    sent, log = sending(http) { send_invite }
    assert sent
    req = http.requests.first
    assert_equal "/v23.0/999/messages", req.path
    assert_equal "Bearer EAAtoken", req["Authorization"]
    body = JSON.parse(req.body)
    assert_equal [ "201001234567", "coachna_coach_invite", "ar" ], [ body["to"], body.dig("template", "name"), body.dig("template", "language", "code") ]
    assert_equal [ "Nile Swim", "https://a", "https://b" ], body.dig("template", "components", 0, "parameters").map { _1["text"] }
    assert_includes log, "[whatsapp] meta sent id=wamid.1 to=***567"
  end

  test "goes to the log, sending nothing, while Meta is off" do
    http = FakeHttp.new
    sent, log = sending(http, SPLIT.merge("WHATSAPP_DRIVER" => nil)) { send_invite }
    refute sent
    assert_empty http.requests
    assert_includes log, "[whatsapp] not set up; coachna_coach_invite (ar) to ***567"
    refute_includes log, "Nile"
  end

  test "SMS_DRIVER=meta alone also sends through Meta" do
    http = FakeHttp.new(response: response(Net::HTTPOK, { messages: [ { id: "wamid.2" } ] }.to_json))
    sent, = sending(http, SPLIT.merge("SMS_DRIVER" => "meta", "WHATSAPP_DRIVER" => nil)) { send_invite }
    assert sent
  end

  test "Meta refusing or not answering returns false and never raises" do
    refused = FakeHttp.new(response: response(Net::HTTPBadRequest, { error: { code: 132001 } }.to_json))
    sent, log = sending(refused) { send_invite }
    refute sent
    assert_includes log, "[whatsapp] meta failed status=400 code=132001 to=***567"
    refute_includes log, "EAAtoken"
    sent, = sending(FakeHttp.new(error: Net::ReadTimeout.new)) { send_invite }
    refute sent
  end

  test "WHATSAPP_DRIVER=meta needs the token and the number id; left out, nothing is needed" do
    with_env(SPLIT) { assert_nil CoachApp::WhatsappMessages.validate_settings! }
    with_env(SPLIT.merge("WHATSAPP_DRIVER" => nil, "META_WHATSAPP_TOKEN" => nil)) { assert_nil CoachApp::WhatsappMessages.validate_settings! }
    %w[META_WHATSAPP_TOKEN META_WHATSAPP_PHONE_NUMBER_ID].each do |name|
      with_env(SPLIT.merge(name => " ")) do
        assert_match(/#{name} must be set when WHATSAPP_DRIVER=meta/, assert_raises(RuntimeError) { CoachApp::WhatsappMessages.validate_settings! }.message)
      end
    end
    with_env(SPLIT.merge("WHATSAPP_DRIVER" => "twilio")) do
      assert_match(/WHATSAPP_DRIVER must be one of meta/, assert_raises(RuntimeError) { CoachApp::WhatsappMessages.validate_settings! }.message)
    end
  end
end
