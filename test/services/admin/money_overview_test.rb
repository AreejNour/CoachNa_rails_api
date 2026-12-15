require "test_helper"

class Admin::MoneyOverviewTest < ActiveSupport::TestCase
  @@seq = 0

  def uniq_phone
    @@seq += 1
    format("+20100%07d", @@seq)
  end

  def make_coach(name)
    Coach.create!(full_name: name, phone: uniq_phone, password_hash: "h", status: "approved")
  end

  # Creates a subscription for `coach` and a payment against it. Returns the subscription.
  def paid_sub(coach, gross:, commission:, status: "paid", purpose: "subscription")
    client = Client.create!(full_name: "Client #{@@seq}", phone: uniq_phone, password_hash: "h")
    pkg = CoachPackage.create!(coach: coach, name: "Plan", price_piastres: gross,
                               duration_days: 30, includes: {})
    sub = Subscription.create!(client: client, coach: coach, package_id: pkg.id, status: "active",
                               price_piastres: gross, commission_percent: 10, commission_piastres: commission,
                               starts_at: Time.current, ends_at: 30.days.from_now)
    Payment.create!(client_id: client.id, purpose: purpose, subscription_id: sub.id,
                    amount_piastres: gross, provider: "simulated", status: status,
                    paid_at: (status == "paid" ? Time.current : nil))
    sub
  end

  test "rolls up two coaches, income-desc, with CoachNa-wide totals" do
    a = make_coach("Coach A")
    b = make_coach("Coach B")
    paid_sub(a, gross: 50_000, commission: 5_000)
    paid_sub(b, gross: 80_000, commission: 12_000)

    overview = Admin::MoneyOverview.call

    assert_equal [ b.id, a.id ], overview.coaches.map(&:coach_id)
    assert_equal 130_000, overview.totals.gross_piastres
    assert_equal 17_000, overview.totals.commission_piastres
    assert_equal 113_000, overview.totals.net_piastres
    assert_equal 2, overview.totals.coach_count
    assert_equal 2, overview.totals.subscription_count
  end

  test "counts only paid payments" do
    a = make_coach("Coach A")
    paid_sub(a, gross: 50_000, commission: 5_000)
    paid_sub(a, gross: 99_000, commission: 9_000, status: "pending")
    paid_sub(a, gross: 99_000, commission: 9_000, status: "failed")
    paid_sub(a, gross: 99_000, commission: 9_000, status: "refunded")

    overview = Admin::MoneyOverview.call

    assert_equal 50_000, overview.totals.gross_piastres
    assert_equal 5_000, overview.totals.commission_piastres
    assert_equal 1, overview.totals.subscription_count
  end

  test "excludes order payments from the money totals" do
    a = make_coach("Coach A")
    paid_sub(a, gross: 50_000, commission: 5_000)
    # a paid order payment (meal order): purpose order, no subscription
    client = Client.create!(full_name: "Order Olive", phone: uniq_phone, password_hash: "h")
    Payment.create!(client_id: client.id, purpose: "order", order_id: SecureRandom.uuid,
                    amount_piastres: 77_000, provider: "simulated", status: "paid", paid_at: Time.current)

    overview = Admin::MoneyOverview.call

    assert_equal 50_000, overview.totals.gross_piastres
  end

  test "net equals gross minus commission for every entry and the totals" do
    a = make_coach("Coach A")
    b = make_coach("Coach B")
    paid_sub(a, gross: 50_000, commission: 5_000)
    paid_sub(b, gross: 80_000, commission: 12_000)

    overview = Admin::MoneyOverview.call

    overview.coaches.each do |c|
      assert_equal c.gross_piastres - c.commission_piastres, c.net_piastres
    end
    assert_equal overview.totals.gross_piastres - overview.totals.commission_piastres,
                 overview.totals.net_piastres
  end

  test "a coach's row matches their M24 earnings summary" do
    a = make_coach("Coach A")
    paid_sub(a, gross: 50_000, commission: 5_000)
    paid_sub(a, gross: 30_000, commission: 4_000)

    row = Admin::MoneyOverview.call.coaches.find { |c| c.coach_id == a.id }
    m24 = CoachApp::Earnings.summary(a)[:summary]

    assert_equal m24[:grossPiastres], row.gross_piastres
    assert_equal m24[:commissionPiastres], row.commission_piastres
    assert_equal m24[:netPiastres], row.net_piastres
    assert_equal m24[:subscriptionCount], row.subscription_count
  end

  test "empty when there are no paid subscription payments" do
    overview = Admin::MoneyOverview.call

    assert_equal [], overview.coaches
    assert_equal 0, overview.totals.gross_piastres
    assert_equal 0, overview.totals.commission_piastres
    assert_equal 0, overview.totals.net_piastres
    assert_equal 0, overview.totals.coach_count
    assert_equal 0, overview.totals.subscription_count
  end
  test "an admin promo code's negative commission leaves the coach's net at the no-code share" do
    coach = Coach.create!(full_name: "Promo Coach", phone: uniq_phone, password_hash: "h",
                          status: "approved", commission_percent: 20)
    client = Client.create!(full_name: "Promo Client", phone: uniq_phone, password_hash: "h")
    pkg = CoachPackage.create!(coach: coach, name: "Plan", price_piastres: 90_000, duration_days: 30, includes: {})
    admin = AdminUser.create!(email: "promo@coachna.app", name: "Promo", password: "Secret123")
    promo = PromoCode.create!(code: "HALF", kind: "percent", value: 50, funded_by: "platform",
                              created_by_admin_id: admin.id)
    # 50% off EGP 900 at 20%: pays 45000, commission 18000 - 45000 = -27000.
    sub = Subscription.create!(client: client, coach: coach, package_id: pkg.id, status: "active",
                               price_piastres: 90_000, commission_percent: 20, commission_piastres: -27_000,
                               discount_piastres: 45_000, promo_code_id: promo.id,
                               starts_at: Time.current, ends_at: 30.days.from_now)
    Payment.create!(client_id: client.id, purpose: "subscription", subscription_id: sub.id,
                    amount_piastres: 45_000, provider: "simulated", status: "paid", paid_at: Time.current)

    row = Admin::MoneyOverview.call.coaches.find { |c| c.coach_id == coach.id }

    assert_equal 45_000, row.gross_piastres
    assert_equal(-27_000, row.commission_piastres)
    assert_equal 90_000 * 80 / 100, row.net_piastres
    assert_equal CoachApp::Earnings.summary(coach)[:summary][:netPiastres], row.net_piastres
  end

  test "refunds come out of income, commission and what the coach is owed, matching their earnings" do
    a = make_coach("Coach A")
    sub = paid_sub(a, gross: 100_000, commission: 15_000)
    paid_sub(a, gross: 50_000, commission: 5_000)
    admin = AdminUser.create!(email: "money-refund@coachna.app", name: "M", password: "Secret123")
    PaymentRefund.create!(payment: sub.payments.first, admin_user_id: admin.id, amount_piastres: 40_000, reason: "r")

    row = Admin::MoneyOverview.call.coaches.find { |c| c.coach_id == a.id }
    m24 = CoachApp::Earnings.summary(a)[:summary]

    assert_equal 110_000, row.gross_piastres
    assert_equal 14_000, row.commission_piastres
    assert_equal 96_000, row.net_piastres
    assert_equal 2, row.subscription_count
    assert_equal [ m24[:grossPiastres], m24[:commissionPiastres], m24[:netPiastres] ],
                 [ row.gross_piastres, row.commission_piastres, row.net_piastres ]
  end

  def training_sub(provider, gross:, commission:, **payment)
    client = Client.create!(full_name: "Client #{@@seq}", phone: uniq_phone, password_hash: "h")
    sub = Subscription.create!(client: client, partner_type: provider.kind == "gym" ? "gym" : "training", provider_id: provider.id, status: "active", price_piastres: gross,
                               commission_percent: 10, commission_piastres: commission, starts_at: Time.current, ends_at: 30.days.from_now)
    Payment.create!({ client_id: client.id, purpose: "subscription", subscription_id: sub.id, amount_piastres: gross,
                      provider: "paymob", status: "paid", paid_at: Time.current }.merge(payment))
  end

  test "training is counted by provider, net of refunds, and the totals agree with the overview page" do
    paid_sub(make_coach("Coach A"), gross: 50_000, commission: 5_000)
    swim = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved")
    gym = Provider.create!(name: "Iron Gym", kind: "gym", status: "approved")
    partly = training_sub(swim, gross: 60_000, commission: 6_000)
    training_sub(swim, gross: 20_000, commission: 2_000)
    training_sub(swim, gross: 99_000, commission: 9_000, refund_needed_at: Time.current)
    training_sub(gym, gross: 10_000, commission: 1_000)
    admin = AdminUser.create!(email: "money-training@coachna.app", name: "M", password: "Secret123")
    PaymentRefund.create!(payment: partly, admin_user_id: admin.id, amount_piastres: 30_000, reason: "r")

    overview = Admin::MoneyOverview.call

    assert_equal [ [ swim.id, "Swim Academy", 50_000, 5_000, 45_000, 2 ], [ gym.id, "Iron Gym", 10_000, 1_000, 9_000, 1 ] ],
                 overview.providers.map { [ _1.provider_id, _1.provider_name, _1.gross_piastres, _1.commission_piastres, _1.net_piastres, _1.subscription_count ] }
    totals = overview.totals
    assert_equal [ 110_000, 11_000, 99_000, 45_000, 54_000 ],
                 [ totals.gross_piastres, totals.commission_piastres, totals.net_piastres, totals.owed_piastres, totals.training_net_piastres ]
    assert_equal [ 4, 1, 2 ], [ totals.subscription_count, totals.coach_count, totals.provider_count ]
    month = Admin::OverviewStats.call.month
    assert_equal [ totals.gross_piastres, totals.commission_piastres ], [ month.revenue_piastres, month.commission_piastres ]
  end
end
