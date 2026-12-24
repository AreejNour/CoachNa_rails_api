require "test_helper"

# Money page periods (owner decisions 2026-12-24: buttons A, read A). A period is read payment by payment, each booking,
# place and refund looked up by id; the numbers must equal today's read (MoneyOverview.shares with a paid_at filter) for the
# same period, in fixed and random cases.
class Admin::MoneyOverviewPeriodTest < ActiveSupport::TestCase
  ZONE = PromoCode::TIME_ZONE
  @@seq = 0

  setup do
    @admin = AdminUser.create!(email: "money-period@coachna.app", name: "M", password: "Secret123")
    @month = Time.current.in_time_zone(ZONE).beginning_of_month
    @range = @month...(@month + 1.month)
  end

  def place = Provider.create!(name: "Place #{@@seq += 1}", kind: "academy", status: "approved")

  def paid(provider, gross:, commission:, paid_at:, refund: 0)
    client = Client.create!(full_name: "Client #{@@seq += 1}", phone: format("+20159%07d", @@seq), password_hash: "h")
    sub = Subscription.create!(client: client, partner_type: "training", provider_id: provider.id, status: "active", price_piastres: gross,
                               commission_percent: 10, commission_piastres: commission, starts_at: paid_at, ends_at: paid_at + 30.days)
    pay = Payment.create!(client_id: client.id, purpose: "subscription", subscription_id: sub.id, amount_piastres: gross,
                          provider: "paymob", status: "paid", paid_at: paid_at)
    PaymentRefund.create!(payment: pay, admin_user_id: @admin.id, amount_piastres: refund, reason: "r") if refund.positive?
    pay
  end

  # Today's read for the same period, rows as the page shows them.
  def old_rows(range)
    shares = Admin::MoneyOverview.shares(Admin::MoneyOverview.payments.where(paid_at: range)) + Admin::MoneyOverview.group_shares(range)
    shares.group_by { _1[:provider_id] }.transform_values { |s| [ s.sum { _1[:gross] }, s.sum { _1[:commission] }, s.size ] }
  end

  def new_rows(range)
    Admin::MoneyOverview.call(range: range).providers.to_h { [ _1.provider_id, [ _1.gross_piastres, _1.commission_piastres, _1.subscription_count ] ] }
  end

  test "fixed cases: refunds, the first and last moment of the month, and payments outside it" do
    a, b = place, place
    paid(a, gross: 10_000, commission: 1_000, paid_at: @month)                           # first moment: in
    paid(a, gross: 20_000, commission: 3_000, paid_at: @month + 3.days, refund: 5_000)   # partly refunded
    paid(b, gross: 7_000, commission: 700, paid_at: @month + 1.month - 1.second)          # last second: in
    paid(b, gross: 9_000, commission: 900, paid_at: @month + 1.month)                     # next month: out
    paid(b, gross: 9_000, commission: 900, paid_at: @month - 1.second)                    # last month: out
    rows = new_rows(@range)
    assert_equal old_rows(@range), rows
    assert_equal [ 25_000, 3_250, 2 ], rows[a.id]
    assert_equal [ 7_000, 700, 1 ], rows[b.id]
  end

  test "200 random payments over three months give the same rows for each month" do
    srand(20261224)
    places = Array.new(6) { place }
    200.times do
      at = @month - 1.month + rand(0..(90 * 24 * 3600)).seconds
      gross = rand(1..50) * 1_000
      paid(places.sample, gross: gross, commission: gross / 10, paid_at: at, refund: rand < 0.2 ? rand(1..gross) : 0)
    end
    [ -1, 0, 1 ].each do |shift|
      range = (@month + shift.months)...(@month + (shift + 1).months)
      assert_equal old_rows(range), new_rows(range), "month #{shift}"
    end
  end

  test "a period is read without going through every payment ever made" do
    paid(place, gross: 10_000, commission: 1_000, paid_at: @month + 1.day)
    sql = []
    sub = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, p| sql << p[:sql] unless p[:name].in?(%w[SCHEMA TRANSACTION]) }
    Admin::MoneyOverview.call(range: @range)
    ActiveSupport::Notifications.unsubscribe(sub)
    assert_equal 2, sql.size, sql.join("\n")
    assert sql.all? { _1.include?("paid_at") }, "every read is limited to the period"
  end
end
