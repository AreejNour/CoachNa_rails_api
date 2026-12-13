require "test_helper"

class Admin::PaymentRefundsControllerTest < ActionDispatch::IntegrationTest
  setup do
    CoachApp::QueuePublisher.adapter = CoachApp::QueuePublisher::TestAdapter.new
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team Lead", password: "Secret123")
    @coach = Coach.create!(full_name: "Coach One", phone: "+201000000701", password_hash: "h", status: "approved")
    @client = Client.create!(phone: "+201000000702", password_hash: "h", full_name: "Client One", email: "c1@example.com")
    @sub = Subscription.create!(client: @client, coach: @coach, status: "active", price_piastres: 25_000,
                                commission_percent: 10, commission_piastres: 2_500,
                                starts_at: Time.current, ends_at: 30.days.from_now)
    @payment = Payment.create!(client_id: @client.id, purpose: "subscription", subscription_id: @sub.id,
                               amount_piastres: 25_000, provider: "paymob", status: "paid", provider_ref: "TX-9",
                               paid_at: Time.current)
    @calls = []
  end

  teardown { CoachApp::QueuePublisher.adapter = nil }

  def sign_in = post("/admin/login", params: { email: "team@coachna.app", password: "Secret123" })

  def with_gateway(result = nil, &block)
    calls = @calls
    impl = lambda do |payment:, amount_piastres:|
      calls << amount_piastres
      raise result if result.is_a?(Exception)

      { provider_ref: "RF-#{calls.size}", details: { "success" => true } }
    end
    swap_method(PaymentGateways::Paymob, :refund!, impl, &block)
  end

  def post_refund(amount_egp:, reason: "Client asked", end_subscription: "0", return_to: nil, remaining: @payment.reload.refundable_piastres)
    post admin_payment_refunds_path(@payment),
         params: { amount_egp: amount_egp, reason: reason, end_subscription: end_subscription, return_to: return_to,
                   remaining_piastres: remaining }.compact
  end

  test "the same form sent twice refunds once" do
    sign_in
    with_gateway do
      post_refund(amount_egp: "100", remaining: 25_000)
      post_refund(amount_egp: "100", remaining: 25_000)
    end
    assert_equal [ 10_000 ], @calls
    assert_equal 1, @payment.refunds.count
    assert_equal "This payment has changed since you opened the page, so nothing was refunded now. " \
                 "EGP 100.00 has been refunded so far. Check it, then try again if you still need to.", flash[:alert]
  end

  test "refunding the other payment settles a possible double" do
    sign_in
    other_sub = Subscription.create!(client: @client, coach: @coach, status: "ended", price_piastres: 25_000,
                                     commission_percent: 10, commission_piastres: 2_500,
                                     starts_at: 2.days.ago, ends_at: 1.day.ago)
    late = Payment.create!(client_id: @client.id, purpose: "subscription", subscription_id: other_sub.id, amount_piastres: 25_000,
                           provider: "paymob", status: "paid", paid_at: Time.current, possible_double_of: @payment.id)
    with_gateway { post_refund(amount_egp: "250", remaining: 25_000) }
    assert_equal [ 25_000 ], @calls
    assert_nil late.reload.possible_double_of
    assert_equal "paid", late.status
  end

  test "a second partial refund from a fresh page still works" do
    sign_in
    with_gateway do
      post_refund(amount_egp: "100", remaining: 25_000)
      post_refund(amount_egp: "100", remaining: 15_000)
    end
    assert_equal [ 10_000, 10_000 ], @calls
  end

  test "a form without the remaining amount is refused" do
    sign_in
    with_gateway do
      post_refund(amount_egp: "100", remaining: nil)
      post_refund(amount_egp: "100", remaining: "abc")
    end
    assert_empty @calls
    assert flash[:alert].present?
  end

  test "the refund form carries the remaining amount and locks its button once confirmed" do
    sign_in
    get admin_client_path(@client)
    assert_select "form[action=?][onsubmit*='disabled']", admin_payment_refunds_path(@payment) do
      assert_select "input[type=hidden][name=remaining_piastres][value=?]", "25000"
    end
  end

  test "needs an admin" do
    with_gateway { post_refund(amount_egp: "100") }
    assert_redirected_to admin_login_path
    assert_empty @calls
  end

  test "refunds the EGP amount in piastres and returns to the page with a notice" do
    sign_in
    with_gateway { post_refund(amount_egp: "100.50", return_to: admin_client_path(@client)) }
    assert_redirected_to admin_client_path(@client)
    assert_equal [ 10_050 ], @calls
    assert_match "Refunded EGP 100.50", flash[:notice]
    refund = @payment.refunds.sole
    assert_equal @admin.id, refund.admin_user_id
    assert_equal "paid", @payment.reload.status
    assert_equal "active", @sub.reload.status
  end

  test "a full refund with the box ticked ends the subscription; default return is the subscription" do
    sign_in
    with_gateway { post_refund(amount_egp: "250", end_subscription: "1", return_to: "https://evil.example/x") }
    assert_redirected_to admin_subscription_path(@sub)
    assert_equal "refunded", @payment.reload.status
    assert_equal "cancelled", @sub.reload.status
    assert_match "subscription ended", flash[:notice]
  end

  test "bad amounts are refused with a message and no gateway call" do
    sign_in
    with_gateway do
      [ "", "abc", "0", "1.234", "-5", "250.01" ].each do |amount|
        post_refund(amount_egp: amount)
        assert flash[:alert].present?, "amount #{amount.inspect}"
      end
      post_refund(amount_egp: "10", reason: " ")
      assert_match "reason", flash[:alert]
    end
    assert_empty @calls
    assert_equal 0, PaymentRefund.count
  end

  test "a gateway refusal shows the gateway's message and records nothing" do
    sign_in
    with_gateway(PaymentGateways::RefundError.new("Insufficient balance")) { post_refund(amount_egp: "100") }
    assert_match "Insufficient balance", flash[:alert]
    assert_equal 0, PaymentRefund.count
  end

  test "gateway succeeds but recording fails: no 500, alert with the ref, error logged, no refund row" do
    sign_in
    io = StringIO.new
    old_logger = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    boom = ->(**) { raise ActiveRecord::StatementInvalid, "db down" }
    begin
      swap_method(::PaymentRefund, :create!, boom) { with_gateway { post_refund(amount_egp: "100.50") } }
    ensure
      Rails.logger = old_logger
    end
    assert_response :redirect
    assert_equal [ 10_050 ], @calls
    assert_equal "Paymob refunded 100.50 EGP (ref RF-1) but it could not be recorded. Do not retry — record it manually.",
                 flash[:alert]
    assert_includes io.string, "payment_id=#{@payment.id}"
    assert_includes io.string, "amount_piastres=10050"
    assert_includes io.string, "gateway_ref=RF-1"
    assert_equal 0, PaymentRefund.count
    assert_equal "paid", @payment.reload.status
  end

  # ---- views ----

  test "the payment pop-up offers a refund form prefilled with the remaining balance" do
    sign_in
    get admin_client_path(@client)
    assert_select "dialog#payment-details-#{@payment.id}" do
      assert_select "form[action=?]", admin_payment_refunds_path(@payment) do
        assert_select "input[name=amount_egp][value=?][max=?]", "250.00", "250.00"
        assert_select "textarea[name=reason][required][maxlength=?]", "500"
        assert_select "input[type=checkbox][name=end_subscription][checked]"
        assert_select "input[name=return_to][value=?]", admin_client_path(@client)
      end
    end
  end

  test "refunds are listed with remaining balance; partly refunded status and columns show" do
    PaymentRefund.create!(payment: @payment, admin_user_id: @admin.id, amount_piastres: 5_000,
                          reason: "Late plan <b>", created_at: Time.utc(2026, 12, 1, 10, 0))
    sign_in
    [ admin_client_path(@client), admin_subscription_path(@sub) ].each do |path|
      get path
      assert_response :ok
      assert_select "table.payments-table thead th", count: 7
      assert_select "table.payments-table thead th", text: "Refunded"
      assert_select "table.payments-table thead th", text: "Remaining"
      assert_select "tr.payment-row td", text: "EGP 50.00"
      assert_select "tr.payment-row td", text: "EGP 200.00"
      assert_select "tr.payment-row .pill", text: "Partly refunded"
      assert_select "dialog#payment-details-#{@payment.id}" do |dialog|
        text = dialog.text
        [ "Late plan <b>", "Team Lead", "01 Dec 2026 12:00", "EGP 50.00", "EGP 200.00" ].each { |t| assert_includes text, t }
        assert_select "input[name=amount_egp][value=?]", "200.00"
        assert_select "input[type=checkbox][name=end_subscription][checked]"
      end
    end
  end

  test "no refund form for payments that can't be refunded" do
    other = Subscription.create!(client: @client, coach: @coach, status: "ended", price_piastres: 1_000,
                                 commission_percent: 10, commission_piastres: 100,
                                 starts_at: Time.current, ends_at: 30.days.from_now)
    sim = Payment.create!(client_id: @client.id, purpose: "subscription", subscription_id: other.id,
                          amount_piastres: 1_000, provider: "simulated", status: "paid", provider_ref: "S-1")
    @payment.update_columns(status: "pending")
    sign_in
    get admin_client_path(@client)
    assert_select "form[action=?]", admin_payment_refunds_path(@payment), count: 0
    assert_select "form[action=?]", admin_payment_refunds_path(sim), count: 0
  end

  test "a fully refunded payment shows no form and nothing remaining" do
    PaymentRefund.create!(payment: @payment, admin_user_id: @admin.id, amount_piastres: 25_000, reason: "All")
    @payment.update_columns(status: "refunded")
    sign_in
    get admin_subscription_path(@sub)
    assert_select "form[action=?]", admin_payment_refunds_path(@payment), count: 0
    assert_select "tr.payment-row .pill", text: "Refunded"
    assert_select "tr.payment-row td", text: "EGP 0.00"
  end

  test "subscriptions can be filtered to those with a partly refunded payment" do
    PaymentRefund.create!(payment: @payment, admin_user_id: @admin.id, amount_piastres: 5_000, reason: "Part")
    other_client = Client.create!(phone: "+201000000703", password_hash: "h", full_name: "Untouched Client")
    Subscription.create!(client: other_client, coach: @coach, status: "active", price_piastres: 1_000,
                         commission_percent: 10, commission_piastres: 100,
                         starts_at: Time.current, ends_at: 30.days.from_now)
    sign_in
    get admin_subscriptions_path(status: "partly_refunded")
    assert_response :ok
    assert_select "option[value=partly_refunded][selected]", text: "Partly refunded"
    assert_includes @response.body, "Client One"
    assert_not_includes @response.body, "Untouched Client"
  end
end
