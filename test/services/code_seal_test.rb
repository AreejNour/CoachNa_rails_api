require "test_helper"

# The same cases as coaches_api src/otp/code-seal.test.ts. test/fixtures/files/code_seal.json is a byte-identical copy of
# coaches_api src/otp/code-seal.fixture.json (the Node test checks it), so each side opens what the other sealed.
class CodeSealTest < ActiveSupport::TestCase
  FIXTURE_PATH = Rails.root.join("test/fixtures/files/code_seal.json")

  setup do
    @fixture = JSON.parse(FIXTURE_PATH.read)
    @saved = ENV.to_h.slice("CODE_QUEUE_KEY", "SMS_DRIVER")
    ENV["CODE_QUEUE_KEY"] = @fixture["key"]
  end

  teardown do
    return unless @saved

    %w[CODE_QUEUE_KEY SMS_DRIVER].each { |name| ENV[name] = @saved&.[](name) }
  end

  test "seals and opens a code" do
    sealed = CodeSeal.seal("482913")
    assert_equal "482913", CodeSeal.open(sealed)
    assert_equal 12 + 16 + 6, Base64.strict_decode64(sealed).bytesize
    assert_not_equal sealed, CodeSeal.seal("482913")
  end

  test "opens the value sealed by Node, and the fixture value sealed here" do
    assert_equal @fixture["code"], CodeSeal.open(@fixture["sealedByNode"])
    assert_equal @fixture["code"], CodeSeal.open(@fixture["sealedByRuby"])
  end

  test "a changed byte fails to open" do
    bytes = Base64.strict_decode64(@fixture["sealedByNode"])
    [ 0, 12, bytes.bytesize - 1 ].each do |at|
      changed = bytes.dup
      changed.setbyte(at, changed.getbyte(at) ^ 0x01)
      assert_raises(CodeSeal::Error) { CodeSeal.open(Base64.strict_encode64(changed)) }
    end
  end

  test "a wrong key fails to open" do
    ENV["CODE_QUEUE_KEY"] = Base64.strict_encode64("\x07" * 32)
    assert_raises(CodeSeal::Error) { CodeSeal.open(@fixture["sealedByNode"]) }
  end

  test "CODE_QUEUE_KEY is required in production unless SMS_DRIVER=console" do
    ENV["CODE_QUEUE_KEY"] = nil
    ENV["SMS_DRIVER"] = "console"
    assert_nothing_raised { CodeSeal.validate_settings!(production: true) }

    ENV["SMS_DRIVER"] = "akedly"
    error = assert_raises(RuntimeError) { CodeSeal.validate_settings!(production: true) }
    assert_equal "CODE_QUEUE_KEY must be set when SMS_DRIVER=akedly", error.message

    ENV["CODE_QUEUE_KEY"] = @fixture["key"]
    assert_nothing_raised { CodeSeal.validate_settings!(production: true) }
  end

  test "no key outside production: boot is fine with one warning, and seal and open raise" do
    ENV["CODE_QUEUE_KEY"] = nil
    ENV["SMS_DRIVER"] = "akedly"
    log = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(log)
    begin
      assert_nothing_raised { CodeSeal.validate_settings!(production: false) }
    ensure
      Rails.logger = original
    end
    assert_equal [ CodeSeal::MISSING_KEY_WARNING ], log.string.lines.map(&:chomp)
    assert_match(/CODE_QUEUE_KEY is not set/, assert_raises(CodeSeal::Error) { CodeSeal.seal("123456") }.message)
    assert_match(/CODE_QUEUE_KEY is not set/, assert_raises(CodeSeal::Error) { CodeSeal.open(@fixture["sealedByNode"]) }.message)
  end

  test "a malformed key stops the boot everywhere" do
    ENV["SMS_DRIVER"] = "console"
    ENV["CODE_QUEUE_KEY"] = Base64.strict_encode64("x" * 16)
    [ true, false ].each do |production|
      assert_raises(RuntimeError) { CodeSeal.validate_settings!(production: production) }
    end
  end
end
