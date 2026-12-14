require "test_helper"

class Admin::SubscriptionsControllerTest < ActionDispatch::IntegrationTest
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

  def make_subscription(client_name:, coach_name:, client_phone: nil, status: "active")
    coach  = Coach.create!(full_name: coach_name, phone: uniq_phone, password_hash: "h", status: "approved")
    client = Client.create!(full_name: client_name, phone: client_phone || uniq_phone, password_hash: "h")
    pkg    = CoachPackage.create!(coach: coach, name: "Gold Plan", price_piastres: 50_000,
                                  duration_days: 30, includes: {})
    Subscription.create!(client: client, coach: coach, package_id: pkg.id, status: status,
                         price_piastres: 50_000, commission_percent: 10, commission_piastres: 5_000,
                         starts_at: Time.current, ends_at: 30.days.from_now)
  end

  test "index lists subscriptions with client and coach names" do
    sign_in
    make_subscription(client_name: "Layla Hassan", coach_name: "Mona Coach")

    get admin_subscriptions_path
    assert_response :ok
    assert_includes @response.body, "Layla Hassan"
    assert_includes @response.body, "Mona Coach"
  end

  test "index filters by status" do
    sign_in
    make_subscription(client_name: "Active Amy", coach_name: "Coach A", status: "active")
    make_subscription(client_name: "Ended Ed", coach_name: "Coach B", status: "ended")

    get admin_subscriptions_path(status: "active")
    assert_response :ok
    assert_includes @response.body, "Active Amy"
    assert_not_includes @response.body, "Ended Ed"
  end

  test "index searches by client name" do
    sign_in
    make_subscription(client_name: "Layla Hassan", coach_name: "Coach A")
    make_subscription(client_name: "Omar Said", coach_name: "Coach B")

    get admin_subscriptions_path(q: "Layla")
    assert_response :ok
    assert_includes @response.body, "Layla Hassan"
    assert_not_includes @response.body, "Omar Said"
  end

  test "index shows an empty state when there are no subscriptions" do
    sign_in
    get admin_subscriptions_path
    assert_response :ok
    assert_includes @response.body, "No subscriptions"
  end

  test "index redirects to login when not signed in" do
    get admin_subscriptions_path
    assert_redirected_to "/admin/login"
  end

  test "show renders the subscription, client, coach, package and price" do
    sign_in
    sub = make_subscription(client_name: "Layla Hassan", coach_name: "Mona Coach",
                            client_phone: "+201119998877")

    get admin_subscription_path(sub)
    assert_response :ok
    assert_includes @response.body, "Layla Hassan"
    assert_includes @response.body, "+201119998877"
    assert_includes @response.body, "Mona Coach"
    assert_includes @response.body, "Gold Plan"
    assert_includes @response.body, "EGP 500.00"
  end

  test "show lists a payment on the subscription" do
    sign_in
    sub = make_subscription(client_name: "Paid Pam", coach_name: "Coach A")
    Payment.create!(client_id: sub.client_id, purpose: "subscription", subscription_id: sub.id,
                    amount_piastres: 50_000, provider: "simulated", status: "paid",
                    paid_at: Time.current)

    get admin_subscription_path(sub)
    assert_response :ok
    assert_includes @response.body, "EGP 500.00"
    assert_includes @response.body, "Paid"
  end

  test "show handles a subscription with no payments" do
    sign_in
    sub = make_subscription(client_name: "Nopay Ned", coach_name: "Coach A")

    get admin_subscription_path(sub)
    assert_response :ok
    assert_includes @response.body, "No payments recorded."
  end

  test "show redirects to login when not signed in" do
    sub = make_subscription(client_name: "Layla Hassan", coach_name: "Coach A")
    get admin_subscription_path(sub)
    assert_redirected_to "/admin/login"
  end
  test "show displays the promo code and discount" do
    sign_in
    sub = make_subscription(client_name: "Promo Pam", coach_name: "Coach A")
    admin = AdminUser.find_by!(email: "team@coachna.app")
    promo = PromoCode.create!(code: "SUMMER50", kind: "percent", value: 50, funded_by: "platform",
                              created_by_admin_id: admin.id)
    sub.update!(promo_code_id: promo.id, discount_piastres: 25_000, commission_piastres: -20_000)

    get admin_subscription_path(sub)
    assert_response :ok
    assert_includes @response.body, "SUMMER50"
    assert_includes @response.body, "EGP 250.00"
  end

  test "index shows the promo code and discount on a row" do
    sign_in
    sub = make_subscription(client_name: "Promo Pam", coach_name: "Coach A")
    admin = AdminUser.find_by!(email: "team@coachna.app")
    promo = PromoCode.create!(code: "SUMMER50", kind: "percent", value: 50, funded_by: "platform",
                              created_by_admin_id: admin.id)
    sub.update!(promo_code_id: promo.id, discount_piastres: 25_000)

    get admin_subscriptions_path
    assert_includes @response.body, "SUMMER50"
    assert_includes @response.body, "EGP 250.00"
  end

  test "the default list hides checkout_open rows" do
    sign_in
    make_subscription(client_name: "Active Amy", coach_name: "Coach A", status: "active")
    make_subscription(client_name: "Open Olga", coach_name: "Coach B", status: "checkout_open")

    get admin_subscriptions_path
    assert_includes @response.body, "Active Amy"
    assert_not_includes @response.body, "Open Olga"
  end

  test "the checkout_open filter shows those rows with their label" do
    sign_in
    make_subscription(client_name: "Active Amy", coach_name: "Coach A", status: "active")
    make_subscription(client_name: "Open Olga", coach_name: "Coach B", status: "checkout_open")

    get admin_subscriptions_path(status: "checkout_open")
    assert_includes @response.body, "Open Olga"
    assert_not_includes @response.body, "Active Amy"
    assert_includes @response.body, "Card form opened, not paid"
  end

  test "the status filter offers checkout_open with its label" do
    sign_in
    get admin_subscriptions_path
    assert_select "a.lf-chip[href=?]", admin_subscriptions_path(filters: "open", status: "checkout_open"), text: "Card form opened, not paid"
  end
  test "the list shows the list price and what was paid" do
    sign_in
    sub = make_subscription(client_name: "Promo Pam", coach_name: "Coach A")
    sub.update!(discount_piastres: 12_345)

    get admin_subscriptions_path
    assert_includes @response.body, "List price"
    assert_includes @response.body, "<th class=\"right\">Paid</th>"
    assert_includes @response.body, "EGP 376.55" # 50000 - 12345
  end

  def replace!(sub)
    sub.update!(status: "cancelled")
    Payment.create!(client_id: sub.client_id, purpose: "subscription", subscription_id: sub.id,
                    amount_piastres: 50_000, provider: "paymob", status: "failed", failure_reason: "replaced")
  end

  test "the default list hides replaced checkouts; the cancelled filter shows them" do
    sign_in
    replace!(make_subscription(client_name: "Replaced Rita", coach_name: "Coach A"))
    cancelled = make_subscription(client_name: "Cancelled Carl", coach_name: "Coach B")
    cancelled.update!(status: "cancelled")
    # An order payment (no subscription) must not break the NOT IN filter.
    Payment.create!(client_id: cancelled.client_id, purpose: "order", order_id: SecureRandom.uuid,
                    amount_piastres: 1_000, provider: "simulated", status: "failed", failure_reason: "replaced")

    get admin_subscriptions_path
    assert_includes @response.body, "Cancelled Carl"
    assert_not_includes @response.body, "Replaced Rita"

    get admin_subscriptions_path(status: "cancelled")
    assert_includes @response.body, "Replaced Rita"
    assert_includes @response.body, "Cancelled Carl"
  end
end
