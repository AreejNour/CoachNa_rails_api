require "test_helper"

class Admin::MoneyControllerTest < ActionDispatch::IntegrationTest
  @@seq = 0

  setup do
    AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
  end

  def sign_in
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  def uniq_phone
    @@seq += 1
    format("+20100%07d", @@seq)
  end

  def paid_sub(coach_name:, gross:, commission:)
    coach  = Coach.create!(full_name: coach_name, phone: uniq_phone, password_hash: "h", status: "approved")
    client = Client.create!(full_name: "Client #{@@seq}", phone: uniq_phone, password_hash: "h")
    pkg    = CoachPackage.create!(coach: coach, name: "Plan", price_piastres: gross,
                                  duration_days: 30, includes: {})
    sub = Subscription.create!(client: client, coach: coach, package_id: pkg.id, status: "active",
                               price_piastres: gross, commission_percent: 10, commission_piastres: commission,
                               starts_at: Time.current, ends_at: 30.days.from_now)
    Payment.create!(client_id: client.id, purpose: "subscription", subscription_id: sub.id,
                    amount_piastres: gross, provider: "simulated", status: "paid", paid_at: Time.current)
  end

  test "index shows the coach, gross, net and CoachNa commission" do
    sign_in
    paid_sub(coach_name: "Mona Coach", gross: 50_000, commission: 5_000)

    get admin_money_path
    assert_response :ok
    assert_includes @response.body, "Mona Coach"
    assert_includes @response.body, "EGP 500.00"  # gross income
    assert_includes @response.body, "EGP 450.00"  # net owed to coach
    assert_includes @response.body, "EGP 50.00"   # CoachNa commission
  end

  test "index puts the totals in stat cards and the coach table in a scroll wrapper" do
    sign_in
    paid_sub(coach_name: "Mona Coach", gross: 50_000, commission: 5_000)

    get admin_money_path
    doc = Nokogiri::HTML(@response.body)
    assert_equal 3, doc.css(".stats .stat").size
    assert doc.at_css(".scroll-x table"), "per-coach table sits in .scroll-x"
    assert_equal "EGP 500.00", doc.at_css("td.right.amount").text.strip
  end

  test "index shows an empty state when there are no paid subscriptions" do
    sign_in
    get admin_money_path
    assert_response :ok
    assert_includes @response.body, "No paid subscriptions yet."
    assert Nokogiri::HTML(@response.body).at_css("p.empty")
  end

  def training_payment(refund_needed_at: nil, subscription_status: "cancelled")
    client   = Client.create!(full_name: "Single Client", phone: uniq_phone, password_hash: "h")
    provider = Provider.create!(name: "Padel House", kind: "trainer", status: "approved")
    sub = Subscription.create!(client: client, coach: nil, partner_type: "training", provider_id: provider.id,
                               provider_package_id: nil, status: subscription_status, price_piastres: 20_000,
                               commission_percent: 10, commission_piastres: 2_000,
                               starts_at: Time.current, ends_at: 1.day.from_now)
    Payment.create!(client_id: client.id, purpose: "subscription", subscription_id: sub.id,
                    amount_piastres: 20_000, provider: "paymob", status: "paid", paid_at: Time.current,
                    refund_needed_at: refund_needed_at)
  end

  test "a refund-needed payment is flagged and not counted as revenue" do
    sign_in
    paid_sub(coach_name: "Mona Coach", gross: 50_000, commission: 5_000)
    training_payment(refund_needed_at: Time.current)

    get admin_money_path
    assert_response :ok
    assert_includes @response.body, "Refund needed"
    assert_includes @response.body, "Padel House"
    assert_includes @response.body, "EGP 200.00"
    totals = Nokogiri::HTML(@response.body).css(".stats .stat .num").map { _1.text.strip }
    assert_equal [ "EGP 500.00", "EGP 50.00", "EGP 450.00" ], totals
  end

  test "a client page labels a single-session subscription and badges its refund-needed payment" do
    sign_in
    payment = training_payment(refund_needed_at: Time.current)
    get "/admin/clients/#{payment.client_id}"
    assert_response :ok
    assert_includes @response.body, "Single session"
    assert_includes @response.body, "Refund needed"
    get "/admin/subscriptions/#{payment.subscription_id}"
    assert_response :not_found
  end

  test "no refund-needed section when there are none" do
    sign_in
    training_payment
    get admin_money_path
    assert_not_includes @response.body, "Refund needed"
  end

  test "the overview and earnings sums skip a refund-needed payment even on a coach subscription" do
    sign_in
    pay = paid_sub(coach_name: "Mona Coach", gross: 50_000, commission: 5_000)
    pay.update!(refund_needed_at: Time.current)
    overview = Admin::MoneyOverview.call
    assert_equal 0, overview.totals.gross_piastres
    assert_equal 0, CoachApp::Earnings.paid_payments(Coach.find_by!(full_name: "Mona Coach")).count
    training_payment(refund_needed_at: Time.current)
    assert_equal [ 0, 0 ], Admin::OverviewStats.send(:revenue, 1.day.ago..1.day.from_now)
  end

  test "index redirects to login when not signed in" do
    get admin_money_path
    assert_redirected_to "/admin/login"
  end
end
