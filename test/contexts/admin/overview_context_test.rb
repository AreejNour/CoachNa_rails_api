require "test_helper"

# The Overview context: six queries whatever the size, and the same month revenue as today's Overview (OverviewStats) and the
# Money page, in fixed and random cases (plan 2026-12-24-admin-overview-data.md, "Results must not change").
class Admin::OverviewContextTest < ActiveSupport::TestCase
  ZONE = PromoCode::TIME_ZONE
  @@seq = 0

  setup do
    @admin = AdminUser.create!(email: "overview-ctx@coachna.app", name: "O", password: "Secret123")
    @now = Time.current.in_time_zone(ZONE)
    @month = @now.beginning_of_month
  end

  def uniq_phone
    @@seq += 1
    format("+20156%07d", @@seq)
  end

  def place(name = "Place #{@@seq += 1}")
    Provider.create!(name: name, kind: "academy", status: "approved")
  end

  def paid(provider, gross:, commission:, paid_at: @now - 1.minute, refund: 0, **extra)
    client = Client.create!(full_name: "Client #{@@seq}", phone: uniq_phone, password_hash: "h")
    sub = Subscription.create!(client: client, partner_type: "training", provider_id: provider.id, status: "active", price_piastres: gross,
                               commission_percent: 10, commission_piastres: commission, starts_at: @now, ends_at: @now + 30.days)
    pay = Payment.create!({ client_id: client.id, purpose: "subscription", subscription_id: sub.id, amount_piastres: gross,
                            provider: "paymob", status: "paid", paid_at: paid_at }.merge(extra))
    PaymentRefund.create!(payment: pay, admin_user_id: @admin.id, amount_piastres: refund, reason: "r") if refund.positive?
    pay
  end

  def load = Admin::OverviewContext.load(now: @now, from: @month, month_start: @month)

  def new_totals
    d = Admin::OverviewDto.new(load, now: @now, month_start: @month)
    [ d.month_revenue_piastres, d.month_commission_piastres ]
  end

  def old_totals
    m = Admin::OverviewStats.call(now: @now, attention: {}).month
    [ m.revenue_piastres, m.commission_piastres ]
  end

  def queries
    count = 0
    sub = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, p| count += 1 unless p[:name].in?(%w[SCHEMA TRANSACTION]) }
    yield
    count
  ensure
    ActiveSupport::Notifications.unsubscribe(sub)
  end

  # A paid group buy of two 1,000 EGP shares; the second share was refunded 300 EGP (PaymentRefund sets refunded_at on it).
  def group_with_partial_refund(provider)
    buyer = Client.create!(full_name: "Buyer #{@@seq}", phone: uniq_phone, password_hash: "h")
    gid = SecureRandom.uuid
    ActiveRecord::Base.connection.execute(ActiveRecord::Base.sanitize_sql_array([ <<~SQL, gid, buyer.id, provider.id, gid, buyer.id, gid, buyer.id ]))
      INSERT INTO group_purchases (id, buyer_client_id, provider_id, pay_mode, status, total_piastres, language, created_at, updated_at)
        VALUES (?, ?, ?, 'all', 'buyer_paid', 200000, 'en', now(), now());
      INSERT INTO group_purchase_people (group_purchase_id, position, kind, client_id, full_name, share_piastres, payer, created_at, updated_at)
        VALUES (?, 0, 'me', ?, '', 100000, 'buyer', now(), now());
      INSERT INTO group_purchase_people (group_purchase_id, position, kind, client_id, full_name, share_piastres, payer, refunded_at,
                                         refunded_piastres, created_at, updated_at)
        VALUES (?, 1, 'friend', ?, 'Friend', 100000, 'buyer', now(), 30000, now(), now());
    SQL
    pay = Payment.create!(client_id: buyer.id, purpose: "group", group_purchase_id: gid, amount_piastres: 200000, provider: "paymob",
                          status: "paid", paid_at: @now - 1.minute)
    PaymentRefund.create!(payment: pay, admin_user_id: @admin.id, amount_piastres: 30000, reason: "r")
  end

  test "a partly refunded group share counts what is left, as on the Money page" do
    group_with_partial_refund(place)
    assert_equal 170_000, new_totals.first
    assert_equal old_totals, new_totals
    last = Admin::OverviewContext.load(now: @now + 1.month, from: @month + 1.month, month_start: @month + 1.month).last_month_piastres
    assert_equal 170_000, last
  end

  test "six queries for one place and for fifty" do
    paid(place, gross: 10_000, commission: 1_000)
    one = queries { load }
    49.times { paid(place, gross: 5_000, commission: 500) }
    assert_equal 6, one
    assert_equal 6, queries { load }
  end

  test "fixed cases: the same month revenue as today's Overview" do
    swim = place("Swim")
    paid(swim, gross: 60_000, commission: 6_000, refund: 30_000)
    paid(swim, gross: 20_000, commission: 2_000)
    paid(swim, gross: 99_000, commission: 9_000, refund_needed_at: @now)
    paid(swim, gross: 7_000, commission: 700, paid_at: @month - 1.minute)
    paid(swim, gross: 3_333, commission: 333, refund: 1_111)
    paid(swim, gross: 1_000, commission: 100, paid_at: @month)
    assert_equal old_totals, new_totals
  end

  test "random cases: the same month revenue as today's Overview" do
    rng = Random.new(20261224)
    places = Array.new(5) { place }
    200.times do
      gross = rng.rand(1_000..90_000)
      paid(places.sample(random: rng), gross: gross, commission: rng.rand(0..gross / 5),
           refund: rng.rand < 0.15 ? rng.rand(1..gross) : 0,
           paid_at: @month + rng.rand(0.0..(@now - @month - 60)) - (rng.rand < 0.1 ? 40.days : 0))
    end
    assert_equal old_totals, new_totals
  end

  test "the comparison fails when the new numbers are off by one piastre" do
    paid(place, gross: 10_000, commission: 1_000)
    off = new_totals.then { |gross, commission| [ gross + 1, commission ] }
    assert_not_equal old_totals, off
  end

  test "last month up to the same moment, net of refunds" do
    swim = place
    paid(swim, gross: 8_000, commission: 800, paid_at: @month - 1.month + 1.minute, refund: 2_000)
    paid(swim, gross: 50_000, commission: 5_000, paid_at: [ @now - 1.month + 1.hour, @month - 1.minute ].min) if @now - 1.month + 1.hour < @month
    assert_equal 6_000, load.last_month_piastres
  end

  test "today's sessions and the oldest waits" do
    provider = place
    branch = provider.branches.create!(name: "Main", status: "active", governorate: "cairo", area: "maadi")
    later = [ @now + 1.hour, @now.end_of_day - 1.minute ].min
    SessionSlot.create!(provider_id: provider.id, branch_id: branch.id, kind: "group", starts_at: later, ends_at: later + 1.minute,
                        capacity: 8, booked_count: 3, status: "open", sport_id: Sport.first.id)
    SessionSlot.create!(provider_id: provider.id, branch_id: branch.id, kind: "group", starts_at: later, ends_at: later + 1.minute,
                        capacity: 8, booked_count: 5, status: "cancelled", sport_id: Sport.first.id)
    Provider.create!(name: "Waiting", kind: "academy", status: "pending_review", profile_submitted_at: @now - 3.days)

    loaded = load
    assert_equal({ "sessions" => 1, "seats" => 3, "cancelled" => 1 }, loaded.today.transform_values(&:to_i))
    assert_equal 1, loaded.next_sessions.size
    assert_equal 3, Admin::OverviewDto.new(loaded, now: @now, month_start: @month).waited_days[:providers]
  end
end
