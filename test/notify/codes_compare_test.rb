require "test_helper"
require "open3"
require "support/notify_compare"
require "support/old_notify/code_send"

# TEMPORARY (notification service, Task 18; remove in Task 15). Phone codes: the old direct send in Ruby
# (test/support/old_notify/code_send.rb, CoachApp::OtpSender) against the new queued send (CodeQueue, then the Node worker's
# handleCode with the driver's real sender, coaches_api src/notify/compare/codes-rails.ts). For each driver and caller both
# must make the same provider call: URL, template, language, number, code and the IP header. NotifyCompare.case! compares
# notify, push, email and WhatsApp rows only, not code-provider calls, so this captures both at the HTTP level the way
# coaches_api src/notify/compare/codes.compare.test.ts does, on NotifyCompare's throwaway database.
# Twilio SMS is left out: the owner is removing that driver (2026-12-22).
# Skipped unless NOTIFY_COMPARE is set: see test/support/notify_compare.rb.
class CodesCompareTest < ActiveSupport::TestCase
  include NotifyCompare::TestCase

  DRIVERS = {
    "console" => { "SMS_DRIVER" => "console" },
    "meta" => { "SMS_DRIVER" => "meta", "META_WHATSAPP_TOKEN" => "cmp-token", "META_WHATSAPP_PHONE_NUMBER_ID" => "999" },
    "whatsapp" => {
      "SMS_DRIVER" => "whatsapp", "TWILIO_ACCOUNT_SID" => "ACcmp", "TWILIO_AUTH_TOKEN" => "cmp-token",
      "TWILIO_WHATSAPP_FROM" => "+15550001111", "TWILIO_WHATSAPP_CONTENT_SID_AR" => "HXcodeAr", "TWILIO_WHATSAPP_CONTENT_SID_EN" => "HXcodeEn"
    },
    "akedly" => { "SMS_DRIVER" => "akedly", "AKEDLY_API_KEY" => "cmp-key", "AKEDLY_PIPELINE_ID" => "cmp-pipe" }
  }.freeze
  EXPECTED_CALLS = { "console" => 1, "meta" => 1, "whatsapp" => 1, "akedly" => 2 }.freeze
  FLOWS = { signup: "en", activation: "ar", reset: nil }.freeze
  IP = "41.33.1.2".freeze

  # Every Net::HTTP request the block's thread makes is recorded (like the Node capture) and answered like the provider.
  module HttpCapture
    def request(req, body = nil, &block)
      calls = Thread.current[:codes_compare_calls]
      return super unless calls

      url = "#{use_ssl? ? "https" : "http"}://#{address}#{req.path}"
      raw = req.body
      parsed = if raw.nil? then nil
               else
                 begin
                   JSON.parse(raw)
                 rescue JSON::ParserError
                   URI.decode_www_form(raw).to_h
                 end
               end
      calls << { "url" => url, "method" => req.method, "ip" => req["x-end-user-ip"], "auth" => req["authorization"], "body" => parsed }
      CodesCompareTest.fake_answer(url)
    end
  end

  def self.fake_answer(url)
    status, klass, body =
      if url.start_with?("https://graph.facebook.com/") then [ "200", Net::HTTPOK, { messages: [ { id: "wamid.cmp" } ] } ]
      elsif url.start_with?("https://api.twilio.com/") then [ "201", Net::HTTPCreated, { sid: "SMcmp" } ]
      elsif url.include?("/transactions/challenge")
        [ "200", Net::HTTPOK, { status: "success", data: { challengeRequired: true, challenge: "cmp1", difficulty: 2, challengeToken: "tok-cmp" } } ]
      elsif url.end_with?("/transactions/send") then [ "200", Net::HTTPOK, { status: "success", data: { transactionReqID: "req-cmp", channels: [ "whatsapp" ] } } ]
      else raise "codes compare: unexpected request #{url}"
      end
    response = klass.new("1.1", status, "OK")
    response.instance_variable_set(:@body, body.to_json)
    response.instance_variable_set(:@read, true)
    response
  end

  # Only for a comparison run (NotifyCompare::TestCase skips before this when NOTIFY_COMPARE is not set): a plain
  # `bin/rails test` never touches Net::HTTP. Once prepended it stays, but records only while the thread-local is set.
  setup do
    Net::HTTP.prepend(HttpCapture) unless Net::HTTP.ancestors.include?(HttpCapture)
    @made = { phones: [], gym_users: [], providers: [], coaches: [], features: [] }
    @saved_env = ENV.to_h.slice(*DRIVERS.values.flat_map(&:keys).uniq)
  end

  teardown do
    next unless @made

    DRIVERS.values.flat_map(&:keys).uniq.each { |key| ENV[key] = @saved_env[key] }
    Current.reset
    NotifyCompare.on_compare_db do
      ids = PhoneVerification.where(phone: @made[:phones]).pluck(:id)
      OutboxMessage.where(kind: "code").where("payload->>'verificationId' in (?)", ids.presence || [ "" ]).delete_all
      PhoneVerification.where(id: ids).delete_all
      GymUser.where(id: @made[:gym_users]).delete_all
      Branch.where(provider_id: @made[:providers]).delete_all
      Provider.where(id: @made[:providers]).delete_all
      Coach.where(id: @made[:coaches]).delete_all
      AppFeature.where(key: @made[:features]).delete_all
    end
  end

  # ---- one flow, the old way and the new way, for the same phone

  def new_phone
    phone = "+2010#{rand(10**8).to_s.rjust(8, "0")}"
    @made[:phones] << phone
    phone
  end

  def local(e164) = e164.sub("+20", "0")

  def make_account(flow, phone)
    case flow
    when :signup
      unless AppFeature.where(key: AppFeature::KIND_KEYS.values, enabled: true).exists?
        AppFeature.create!(key: "private_coaches", enabled: true)
        @made[:features] << "private_coaches"
      end
    when :activation
      place = Provider.create!(name: "Cmp code #{SecureRandom.hex(3)}", kind: "academy", status: "approved")
      @made[:providers] << place.id
      @made[:gym_users] << GymUser.create!(provider: place, name: "Sara", phone: phone, status: "invited").id
    when :reset
      @made[:coaches] << Coach.create!(phone: phone, password_hash: "x", full_name: "Cmp Code").id
    end
  end

  def call(flow, way, phone, lang)
    args = { phone: local(phone), country: "EG", lang: lang }
    if way == :old
      { signup: -> { OldNotify::CodeSend.provider_signup(**args) }, activation: -> { OldNotify::CodeSend.provider_activation(**args) },
        reset: -> { OldNotify::CodeSend.password_reset(**args) } }.fetch(flow).call
    else
      { signup: -> { ProviderApp::Signup.request_otp(**args) }, activation: -> { ProviderApp::Activation.request_otp(**args) },
        reset: -> { PasswordReset.request_code(**args) } }.fetch(flow).call
    end
  end

  # The old way in Ruby: the provider calls (and the console driver's log line) the request made.
  def capture_old(flow, phone, lang)
    calls = []
    lines = StringIO.new
    saved_logger = Rails.logger
    Rails.logger = Logger.new(lines)
    Thread.current[:codes_compare_calls] = calls
    answer = call(flow, :old, phone, lang)
    lines.string.each_line { |line| calls << { "console" => line[/\[otp\] code for .*/] } if line.include?("[otp] code for ") }
    { calls: calls, code: answer.fetch(:devCode) }
  ensure
    Thread.current[:codes_compare_calls] = nil
    Rails.logger = saved_logger
  end

  def refs(phone) = PhoneVerification.where(phone: phone).pluck(:provider_ref)

  # Runs every case's old way now, and its new way up to the queued row; the Node worker's turn comes after, for all at once.
  def prepare(driver, flow, break_template: false, new_without_ip: false)
    DRIVERS[driver].each { |key, value| ENV[key] = value }
    Current.end_user_ip = IP
    phone = new_phone
    make_account(flow, phone)
    lang = FLOWS[flow]

    old = capture_old(flow, phone, lang)
    old_refs = refs(phone)
    PhoneVerification.where(phone: phone).delete_all

    Thread.current[:codes_compare_calls] = direct = []
    Current.end_user_ip = nil if new_without_ip
    answer = call(flow, :new, phone, lang)
    Thread.current[:codes_compare_calls] = nil
    raise "the new way sent directly" if direct.any?

    verification = PhoneVerification.find_by!(phone: phone)
    row = OutboxMessage.where(kind: "code").where("payload->>'verificationId' = ?", verification.id).sole
    { name: "#{driver} #{flow}#{" broken" if break_template}", driver: driver, phone: phone, old: old, old_refs: old_refs,
      new_code: answer.fetch(:devCode), outbox_id: row.id, break_template: break_template }
  ensure
    Thread.current[:codes_compare_calls] = nil
  end

  # The Node worker's turn for every prepared case: handleCode with the driver's real sender, every call recorded.
  def run_node(cases)
    dir = Rails.root.join("tmp", "notify-compare", "codes")
    FileUtils.mkdir_p(dir)
    input = dir.join("in.json")
    output = dir.join("out.json")
    File.delete(output) if File.exist?(output)
    every_key = DRIVERS.values.flat_map(&:keys).uniq
    File.write(input, JSON.generate(cases.map do |c|
      { name: c[:name], outboxId: c[:outbox_id], breakTemplate: c[:break_template],
        settings: every_key.index_with { DRIVERS[c[:driver]][_1] } }
    end))
    npx = Gem.win_platform? ? "npx.cmd" : "npx"
    env = { "DATABASE_URL" => NotifyCompare.url, "CODE_QUEUE_KEY" => ENV.fetch("CODE_QUEUE_KEY") }
    text, status = Open3.capture2e(env, npx, "tsx", "src/notify/compare/codes-rails.ts", input.to_s, output.to_s, chdir: NotifyCompare::COACHES_API)
    raise "codes-rails.ts failed (exit #{status.exitstatus}):\n#{text}" unless status.success?

    JSON.parse(File.read(output, encoding: "UTF-8"))
  end

  # ---- comparing, as codes.compare.test.ts does

  def without_code(calls, code)
    text = JSON.generate(calls)
    raise "codes compare: the call does not carry the code the person was given" unless text.include?(code)

    JSON.parse(text.gsub(code, "<code>"))
  end

  def flatten(value, path = "", out = {})
    pairs = case value
            when Hash then value.to_a
            when Array then value.each_with_index.map { |v, i| [ i.to_s, v ] }
            end
    return out.merge!(path => value) unless pairs

    pairs.each { |key, v| flatten(v, path.empty? ? key.to_s : "#{path}.#{key}", out) }
    out
  end

  def diff_calls(old_calls, new_calls)
    a = flatten(old_calls)
    b = flatten(new_calls)
    (a.keys | b.keys).sort.reject { |k| a[k] == b[k] }.map { |k| "#{k}: #{a[k].to_json} → #{b[k].to_json}" }
  end

  def compare_all(cases)
    results = NotifyCompare.on_compare_db { run_node(cases) }
    cases.to_h do |c|
      lines = diff_calls(without_code(c[:old][:calls], c[:old][:code]), without_code(results.fetch(c[:name]), c[:new_code]))
      [ c[:name], lines ]
    end
  end

  test "every driver and caller: the old direct send and the new queued send make the same provider call" do
    cases = NotifyCompare.on_compare_db do
      DRIVERS.keys.flat_map { |driver| FLOWS.keys.map { |flow| prepare(driver, flow) } }
    end
    lines = compare_all(cases)

    NotifyCompare.on_compare_db do
      cases.each do |c|
        assert_equal EXPECTED_CALLS[c[:driver]], c[:old][:calls].size, "#{c[:name]}: the old way's calls"
        row = OutboxMessage.find(c[:outbox_id])
        assert row.processed_at, "#{c[:name]}: the worker finished the row"
        assert_equal [ nil, nil ], row.payload.values_at("sealed", "ip"), "#{c[:name]}: sealed code and IP erased"
        next unless c[:driver] == "akedly"

        assert_equal [ "req-cmp" ], c[:old_refs]
        assert_equal [ "req-cmp" ], refs(c[:phone])
      end
    end
    Rails.logger.info("[codes-compare] #{lines.size} cases: #{lines.transform_values(&:size)}")
    puts "\n[codes-compare] #{lines.size} cases, #{lines.values.sum(&:size)} difference(s)"
    lines.each { |name, l| puts "  #{name}: #{l.size} difference(s)#{l.map { "\n    #{_1}" }.join}" }
    assert_equal({}, lines.reject { |_, l| l.empty? })
    assert_equal 12, lines.size
  end

  test "mistake check: a code queued without the IP is a difference in every Akedly case" do
    cases = NotifyCompare.on_compare_db { FLOWS.keys.map { |flow| prepare("akedly", flow, new_without_ip: true) } }
    lines = compare_all(cases)

    puts "\n[codes-compare] IP mistake check: #{lines.inspect}"
    assert_equal FLOWS.keys.map { "akedly #{_1}" }, lines.keys
    lines.each_value { |l| assert_equal [ '0.ip: "41.33.1.2" → null', '1.ip: "41.33.1.2" → null' ], l }
  end

  test "mistake check: a changed template name on the new path is a difference" do
    cases = NotifyCompare.on_compare_db { [ prepare("meta", :signup, break_template: true) ] }
    lines = compare_all(cases)

    puts "\n[codes-compare] mistake check: #{lines.values.first.inspect}"
    assert_equal [ '0.body.template.name: "coachna_code" → "coachna_codx"' ], lines.values.first
  end
end
