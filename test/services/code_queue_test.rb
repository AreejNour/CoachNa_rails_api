require "test_helper"
require "support/queued_codes"

# Task 18: Rails queues phone codes (`code` outbox rows) for the Node worker's handleCode, the same payload as Node's
# queueCode (coaches_api src/otp/code.queue.ts).
class CodeQueueTest < ActiveSupport::TestCase
  include QueuedCodes

  PHONE = "+201077700011".freeze
  OTP = PhoneOtp.new("provider")

  setup do
    @publisher = CoachApp::QueuePublisher::TestAdapter.new
    CoachApp::QueuePublisher.adapter = @publisher
    Current.end_user_ip = "41.33.1.2"
  end

  teardown do
    CoachApp::QueuePublisher.adapter = nil
    Current.reset
  end

  def published_ids = @publisher.published.select { _1[:routing_key] == "code" }.map { JSON.parse(_1[:body])["outboxId"] }

  test "enqueue! writes a code row: the code sealed, the language, the request's IP, Node's exact keys" do
    verification = PhoneVerification.create!(phone: PHONE, account_type: "provider", purpose: "signup", code_hash: "x",
                                             expires_at: 5.minutes.from_now)
    id = CodeQueue.enqueue!(verification_id: verification.id, code: "482913", lang: "en")

    row = OutboxMessage.find(id)
    assert_equal "code", row.kind
    assert_equal %w[ip lang sealed v verificationId], row.payload.keys.sort
    assert_equal({ "v" => 1, "verificationId" => verification.id, "lang" => "en", "ip" => "41.33.1.2" }, row.payload.except("sealed"))
    assert_equal "482913", CodeSeal.open(row.payload["sealed"])
    assert_not_includes row.payload.to_json, "482913"
  end

  test "enqueue! publishes after the commit, never on a rollback" do
    kept = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      kept = CodeQueue.enqueue!(verification_id: SecureRandom.uuid, code: "111111", lang: "ar")
      assert_empty published_ids, "published before the commit"
    end
    assert_equal [ kept ], published_ids

    ActiveRecord::Base.transaction(requires_new: true) do
      CodeQueue.enqueue!(verification_id: SecureRandom.uuid, code: "222222", lang: "ar")
      raise ActiveRecord::Rollback
    end
    assert_equal [ kept ], published_ids
  end

  test "a language other than ar or en is queued as ar, as every old sender did; no IP is null" do
    Current.end_user_ip = nil
    [ nil, "fr", "", "en" ].each do |lang|
      row = OutboxMessage.find(CodeQueue.enqueue!(verification_id: SecureRandom.uuid, code: "123456", lang: lang))
      assert_equal(lang == "en" ? "en" : "ar", row.payload["lang"])
      assert row.payload.key?("ip")
      assert_nil row.payload["ip"]
    end
  end

  test "issue! makes the code and queues it in one transaction, and answers PhoneOtp#create's hash" do
    otp = CodeQueue.issue!(OTP, PHONE, "en")

    assert_equal %i[code expires_in_seconds verification_id], otp.keys.sort
    assert_equal 300, otp[:expires_in_seconds]
    codes = queued_codes(PHONE)
    assert_equal 1, codes.size
    assert_equal({ phone: PHONE, code: otp[:code], lang: "en", ip: "41.33.1.2" }, codes.first.slice(:phone, :code, :lang, :ip))
    assert_equal otp[:verification_id], codes.first[:verification_id]
    assert_equal [ codes.first[:row].id ], published_ids
  end

  test "a failed enqueue leaves no code row that would block a resend" do
    swap_method(CodeSeal, :seal, ->(*) { raise CodeSeal::Error, "boom" }) do
      assert_raises(CodeSeal::Error) { CodeQueue.issue!(OTP, PHONE, "ar") }
    end
    assert_not PhoneVerification.exists?(phone: PHONE)
    assert_empty queued_codes(PHONE)

    assert CodeQueue.issue!(OTP, PHONE, "ar")[:code]
  end

  test "a request refused by the limits queues nothing" do
    CodeQueue.issue!(OTP, PHONE, "ar")
    assert_raises(ApiError) { CodeQueue.issue!(OTP, PHONE, "ar") }
    assert_equal 1, queued_codes(PHONE).size
  end

  test "the queued path never sends directly" do
    sent = direct_sends { CodeQueue.issue!(OTP, PHONE, "ar") }
    assert_empty sent
  end

  test "ready? with the key, or in production; without it elsewhere false, with one warning" do
    assert CodeQueue.ready?
    without_code_queue_key do
      assert CodeQueue.ready?(production: true)
      lines = logged do
        assert_not CodeQueue.ready?
        assert_not CodeQueue.ready?
      end
      assert_equal 1, lines.scan(CodeQueue::DIRECT_SEND_WARNING).size
    end
  end

  test "dev fallback: without the key issue! sends directly, as before, and queues nothing" do
    otp = nil
    sent = without_code_queue_key { direct_sends { otp = CodeQueue.issue!(OTP, PHONE, "en") } }

    assert_equal [ [ PHONE, otp[:code], "en" ] ], sent
    assert_empty queued_codes(PHONE)
    assert PhoneVerification.exists?(phone: PHONE)
  end

  test "dev fallback: a failed direct send is still 502, as before" do
    without_code_queue_key do
      swap_method(CoachApp::OtpSender, :deliver, ->(*) { raise ApiError.new(502, "could not send code") }) do
        error = assert_raises(ApiError) { CodeQueue.issue!(OTP, PHONE, "ar") }
        assert_equal 502, error.status
      end
    end
  end
end
