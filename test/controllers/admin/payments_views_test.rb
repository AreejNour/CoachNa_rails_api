require "test_helper"

class Admin::PaymentsViewsTest < ActionDispatch::IntegrationTest
  setup do
    @admin  = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
    @coach  = Coach.create!(full_name: "Coach One", phone: "+201000000401", password_hash: "h", status: "approved")
    @client = Client.create!(phone: "+201000000402", password_hash: "h", full_name: "Client One")
    @promo  = PromoCode.create!(code: "SUMMER50", kind: "percent", value: 50, funded_by: "platform",
                                created_by_admin_id: @admin.id)
    @sub = Subscription.create!(client: @client, coach: @coach, status: "active", price_piastres: 50_000,
                                commission_percent: 10, commission_piastres: 5_000,
                                promo_code_id: @promo.id, discount_piastres: 25_000,
                                starts_at: Time.current, ends_at: 30.days.from_now)
  end

  def pay(attrs = {})
    sub = attrs.delete(:sub) || @sub
    Payment.create!({ client_id: @client.id, purpose: "subscription", subscription_id: sub.id,
                      amount_piastres: 25_000, provider: "paymob", status: "paid" }.merge(attrs))
  end

  # The payments table allows one payment per subscription, so extra payments get their own.
  def other_sub
    Subscription.create!(client: @client, coach: @coach, status: "ended", price_piastres: 50_000,
                         commission_percent: 10, commission_piastres: 5_000,
                         starts_at: Time.current, ends_at: 30.days.from_now)
  end

  def rich_payment
    pay(provider_ref: "TX-111", provider_order_id: "ORD-222", provider_intention_id: "INT-333",
        method: "card", card_brand: "MasterCard", card_last4: "2346",
        paid_at: Time.utc(2026, 11, 28, 14, 2), created_at: Time.utc(2026, 11, 28, 14, 0),
        provider_details: { "id" => 111, "success" => true, "note" => "<script>x</script>",
                            "data" => { "message" => "Approved" } })
  end

  test "client page lists payments newest first with total paid and details" do
    older = pay(sub: other_sub, amount_piastres: 10_000, created_at: Time.utc(2026, 11, 1, 10, 0), provider_ref: "OLD-1")
    rich_payment
    pay(sub: other_sub, status: "failed", amount_piastres: 7_000, failure_reason: "Insufficient funds",
        created_at: Time.utc(2026, 11, 29, 10, 0), provider_ref: "FAIL-1")

    get admin_client_path(@client)
    assert_response :ok
    body = @response.body
    assert_includes body, "Payments"
    assert_includes body, "EGP 350.00"                # total paid: 100 + 250, failed excluded
    assert_includes body, "MasterCard •••• 2346"
    assert_includes body, "28 Nov 2026 16:02"          # 14:02 UTC = 16:02 Cairo (winter)
    %w[TX-111 ORD-222 INT-333].each { |id| assert_includes body, id }
    assert_includes body, "Insufficient funds"
    assert_includes body, "SUMMER50"
    assert_includes body, "EGP 250.00"                 # discount
    assert_includes body, "All Paymob data"
    assert_includes body, "success"
    assert_includes body, "Approved"
    assert_not_includes body, "hmac"
    assert_not_includes body, "<script>x</script>"
    assert_includes body, "&lt;script&gt;"
    assert_operator body.index("FAIL-1"), :<, body.index("TX-111")
    assert_operator body.index("TX-111"), :<, body.index(older.provider_ref)
  end

  test "client page with no payments renders" do
    get admin_client_path(@client)
    assert_response :ok
    assert_includes @response.body, "No payments"
  end

  test "old payment with nulls shows dashes" do
    pay(status: "pending", method: nil, paid_at: nil)
    get admin_client_path(@client)
    assert_response :ok
    assert_includes @response.body, "—"
    assert_not_includes @response.body, "••••"
    assert_not_includes @response.body, "All Paymob data"
  end

  test "subscription page shows the same payment fields in Cairo time" do
    rich_payment
    get admin_subscription_path(@sub)
    assert_response :ok
    body = @response.body
    assert_includes body, "MasterCard •••• 2346"
    assert_includes body, "28 Nov 2026 16:02"
    %w[TX-111 ORD-222 INT-333 SUMMER50].each { |s| assert_includes body, s }
    assert_includes body, "All Paymob data"
    assert_not_includes body, "hmac"
  end

  test "subscription page with a null-heavy payment renders" do
    pay(status: "pending", paid_at: nil)
    get admin_subscription_path(@sub)
    assert_response :ok
  end

  test "wallet payment shows Wallet plus type; source key is listed" do
    pay(method: "wallet", card_brand: "vodafone", card_last4: "5678", provider_ref: "W-1",
        provider_details: { "_source" => "webhook", "id" => 9 })
    [ admin_client_path(@client), admin_subscription_path(@sub) ].each do |path|
      get path
      assert_includes @response.body, "Wallet vodafone"
      assert_includes @response.body, "Received via"
      assert_includes @response.body, "webhook"
    end
  end

  test "compact table row has seven columns; clicking it opens a pop-up with the rest" do
    rich_payment
    get admin_client_path(@client)
    pid = Payment.last.id
    assert_select "table.payments-table thead th", count: 7
    assert_select "tr.payment-row td", count: 7
    assert_select "tr.payment-row[data-dialog=?]", "payment-details-#{pid}"
    assert_select "tr.payment-row button[data-dialog=?]", "payment-details-#{pid}"
    assert_select "tr.payment-details", count: 0
    assert_select "dialog#payment-details-#{pid}.action-dialog" do |dialog|
      %w[TX-111 ORD-222 INT-333 SUMMER50 All\ Paymob\ data].each { |t| assert_includes dialog.text, t }
      assert_select dialog, "button[data-close-dialog]"
    end
    assert_select "tr.payment-row td", text: /MasterCard •••• 2346/
  end

  test "For column links coach and package for subscriptions, Order for orders, never crashes on nil" do
    pkg = CoachPackage.create!(coach: @coach, name: "Gold Pack", duration_days: 30, price_piastres: 50_000, includes: {})
    @sub.update!(package_id: pkg.id)
    pay
    get admin_client_path(@client)
    assert_response :ok
    assert_select "tr.payment-row td", text: "Coach One · Gold Pack"
    assert_select "a[href=?]", admin_subscription_path(@sub)

    pay(sub: other_sub, purpose: "order", subscription_id: nil)
    gym = Subscription.create!(client: @client, coach: nil, partner_type: "gym", status: "ended",
                               price_piastres: 1000, commission_percent: 0, commission_piastres: 0,
                               starts_at: Time.current, ends_at: 30.days.from_now)
    pay(sub: gym)
    get admin_client_path(@client)
    assert_response :ok
    assert_select "tr.payment-row td", text: "Order"
    assert_select "tr.payment-row td", text: "Gym"
  end

  test "wallet pan is masked in flat, flat-underscore and nested records; card unchanged" do
    h = ->(m, d) { Class.new { include AdminHelper }.new.payment_detail_value(Payment.new(method: m), *d) }
    assert_equal "•••• 1234", h.("wallet", [ "source_data.pan", "01012341234" ])
    assert_equal "•••• 1234", h.("wallet", [ "source_data_pan", "01012341234" ])
    assert_equal "•••• 1234", h.("wallet", [ "source_data", { "pan" => "01012341234" } ]).then { |j| JSON.parse(j)["pan"] }
    assert_equal "•••• 1234", h.(nil, [ "source_data.pan", "01012341234" ])
    assert_equal "2346", h.("card", [ "source_data.pan", "2346" ])
    pay(method: "wallet", provider_details: { "source_data.pan" => "01012341234", "source_data.type" => "wallet" })
    get admin_subscription_path(@sub)
    assert_not_includes @response.body, "01012341234"
    assert_includes @response.body, "•••• 1234"
  end

  test "wallet label drops duplicate brand, pan masked, source labelled, zero discount dashed" do
    assert_equal "Wallet", Payment.new(method: "wallet", card_brand: "Wallet").card_label
    pay(method: "wallet", card_brand: "wallet", provider_details: { "_source" => "webhook", "source_data" => { "pan" => "01012341234" } })
    get admin_subscription_path(@sub)
    assert_includes @response.body, "Received via"
    assert_includes @response.body, "•••• 1234"
    assert_not_includes @response.body, "01012341234"
    assert_not_includes @response.body, "Wallet wallet"
    @sub.update!(promo_code_id: nil, discount_piastres: 0)
    get admin_client_path(@client)
    assert_not_includes @response.body, "EGP 0.00"
  end

  test "subscription page times are Cairo" do
    @sub.update!(starts_at: Time.utc(2026, 11, 28, 14, 2))
    get admin_subscription_path(@sub)
    assert_includes @response.body, "28 Nov 2026 16:02"
  end

  test "payment helpers" do
    p = Payment.new(card_brand: "Visa", card_last4: "4242")
    assert_equal "Visa •••• 4242", p.card_label
    assert_nil Payment.new.card_label
    assert_equal "Visa", Payment.new(card_brand: "Visa").card_label
    assert_equal "•••• 4242", Payment.new(card_last4: "4242").card_label
  end

  test "cairo_time handles summer time and midnight" do
    helpers = Class.new { include ActionView::Helpers::NumberHelper; include AdminHelper }.new
    assert_equal "28 Nov 2026 16:02", helpers.cairo_time(Time.utc(2026, 11, 28, 14, 2))
    assert_equal "15 Jul 2026 17:02", helpers.cairo_time(Time.utc(2026, 7, 15, 14, 2))
    assert_equal "02 Dec 2026 00:30", helpers.cairo_time(Time.utc(2026, 12, 1, 22, 30))
    assert_equal "—", helpers.cairo_time(nil)
  end

  test "coach reviews tab shows photo count" do
    review = CoachReview.create!(coach: @coach, client: @client, rating: 5, status: "visible", body: "Nice")
    ReviewPhoto.create!(review_id: review.id, kind: "before", storage_key: "k1", consent_given_at: Time.current)
    ReviewPhoto.create!(review_id: review.id, kind: "after", storage_key: "k2", consent_given_at: Time.current)
    get admin_coach_path(@coach, tab: "reviews")
    assert_select "th", text: "Photos"
    assert_select "td", text: "2"
  end

  test "reviews index title matches the filter" do
    get admin_reviews_path(status: "visible")
    assert_select ".page-head .sub", text: /Waiting for moderation/, count: 0
    assert_select "a.lf-chip.on", text: "Visible"
  end
end
