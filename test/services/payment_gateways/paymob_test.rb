require "test_helper"

class PaymentGateways::PaymobTest < ActiveSupport::TestCase
  FakeResponse = Struct.new(:code, :body)

  # Records each request and answers with `response` (or raises it when it is an exception).
  class FakeHttp
    attr_reader :requests

    def initialize(response)
      @response = response
      @requests = []
    end

    def request(req)
      @requests << req
      raise @response if @response.is_a?(Exception)

      @response
    end
  end

  setup do
    @env = ENV.to_h.slice("PAYMOB_SECRET_KEY", "PAYMOB_BASE_URL")
    ENV["PAYMOB_SECRET_KEY"] = "sk_test_secret"
    ENV.delete("PAYMOB_BASE_URL")
    @payment = Payment.new(provider: "paymob", provider_ref: "574588", amount_piastres: 25_000)
  end

  teardown do
    %w[PAYMOB_SECRET_KEY PAYMOB_BASE_URL].each { |k| @env.key?(k) ? ENV[k] = @env[k] : ENV.delete(k) }
  end

  # Runs the block with Net::HTTP.start answering through a FakeHttp; returns [result_or_error, fake, start_args].
  def with_http(response)
    fake = FakeHttp.new(response)
    started = []
    start = lambda { |*args, **kwargs, &blk| started << [ args, kwargs ]; blk.call(fake) }
    original = Net::HTTP.method(:start)
    Net::HTTP.define_singleton_method(:start) { |*a, **k, &b| start.call(*a, **k, &b) }
    yield fake, started
  ensure
    Net::HTTP.define_singleton_method(:start, original)
  end

  def success_body
    { id: 579305, amount_cents: 10_000, success: true, is_refund: true, parent_transaction: 574588,
      hmac: "secret-sig", order: { id: 1, hmac: "nested" } }.to_json
  end

  test "posts the transaction id and amount_cents with the secret key and returns the refund id" do
    with_http(FakeResponse.new("200", success_body)) do |fake, started|
      result = PaymentGateways::Paymob.refund!(payment: @payment, amount_piastres: 10_000)

      assert_equal "579305", result[:provider_ref]
      assert_equal true, result[:details]["success"]
      assert_equal [ "accept.paymob.com", 443 ], started.first[0]
      assert_equal true, started.first[1][:use_ssl]
      req = fake.requests.first
      assert_equal "POST", req.method
      assert_equal "/api/acceptance/void_refund/refund", req.path
      assert_equal "Token sk_test_secret", req["Authorization"]
      assert_equal "application/json", req["Content-Type"]
      assert_equal({ "transaction_id" => "574588", "amount_cents" => 10_000 }, JSON.parse(req.body))
    end
  end

  test "uses PAYMOB_BASE_URL when set" do
    ENV["PAYMOB_BASE_URL"] = "http://paymob.local:8080"
    with_http(FakeResponse.new("200", success_body)) do |_fake, started|
      PaymentGateways::Paymob.refund!(payment: @payment, amount_piastres: 10_000)
      assert_equal [ "paymob.local", 8080 ], started.first[0]
      assert_equal false, started.first[1][:use_ssl]
    end
  end

  test "a refusal raises RefundError with Paymob's message" do
    body = { message: "Requested Refund Amount is greater than the maximum refund amount permissible." }.to_json
    with_http(FakeResponse.new("400", body)) do
      error = assert_raises(PaymentGateways::RefundError) do
        PaymentGateways::Paymob.refund!(payment: @payment, amount_piastres: 10_000)
      end
      assert_includes error.message, "Requested Refund Amount is greater"
    end
  end

  test "a 200 answer that is not a success raises with the transaction message" do
    body = { id: 1, success: false, data: { message: "Insufficient balance" } }.to_json
    with_http(FakeResponse.new("200", body)) do
      error = assert_raises(PaymentGateways::RefundError) do
        PaymentGateways::Paymob.refund!(payment: @payment, amount_piastres: 10_000)
      end
      assert_includes error.message, "Insufficient balance"
    end
  end

  test "a non-JSON error answer still raises with the HTTP status" do
    with_http(FakeResponse.new("502", "<html>bad gateway</html>")) do
      error = assert_raises(PaymentGateways::RefundError) do
        PaymentGateways::Paymob.refund!(payment: @payment, amount_piastres: 10_000)
      end
      assert_includes error.message, "502"
      assert_not_includes error.message, "<html>"
    end
  end

  test "an error body with no message falls back to the HTTP status" do
    with_http(FakeResponse.new("400", { error: "x" }.to_json)) do
      error = assert_raises(PaymentGateways::RefundError) do
        PaymentGateways::Paymob.refund!(payment: @payment, amount_piastres: 10_000)
      end
      assert_includes error.message, "400"
      assert_not_includes error.message, "false"
    end
  end

  test "a network failure raises RefundError telling the admin to check Paymob" do
    with_http(Net::ReadTimeout.new) do
      error = assert_raises(PaymentGateways::RefundError) do
        PaymentGateways::Paymob.refund!(payment: @payment, amount_piastres: 10_000)
      end
      assert_includes error.message, "Paymob dashboard"
    end
  end

  test "without a secret key it raises before any request and never shows a key" do
    ENV.delete("PAYMOB_SECRET_KEY")
    with_http(FakeResponse.new("200", success_body)) do |fake|
      error = assert_raises(PaymentGateways::RefundError) do
        PaymentGateways::Paymob.refund!(payment: @payment, amount_piastres: 10_000)
      end
      assert_includes error.message, "PAYMOB_SECRET_KEY"
      assert_empty fake.requests
    end
  end

  test "PaymentGateways.for finds Paymob and nothing else" do
    assert_equal PaymentGateways::Paymob, PaymentGateways.for("paymob")
    assert_nil PaymentGateways.for("simulated")
    assert_nil PaymentGateways.for(nil)
  end
end
