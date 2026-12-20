require "test_helper"

class Admin::OverviewStatsTest < ActiveSupport::TestCase
  CAIRO = PromoCode::TIME_ZONE
  # Mid-month in Cairo, so "last month" and "this month" are unambiguous.
  NOW = CAIRO.local(2026, 12, 10, 12, 0)

  @@seq = 0
  def uniq_phone
    @@seq += 1
    format("+20177%07d", @@seq)
  end

  def make_coach(name, status, submitted: NOW)
    Coach.create!(full_name: name, phone: uniq_phone, password_hash: "h", status: status,
                  specialties: [ "weight_loss" ], profile_submitted_at: submitted)
  end

  def make_client(name = "Client", created_at: NOW)
    Client.create!(full_name: name, phone: uniq_phone, password_hash: "h", created_at: created_at)
  end

  def make_sub(coach, client, status: "active", starts_at: NOW, commission: 5_000)
    pkg = CoachPackage.create!(coach: coach, name: "Plan", price_piastres: 50_000, duration_days: 30, includes: {})
    Subscription.create!(client: client, coach: coach, package_id: pkg.id, status: status,
                         price_piastres: 50_000, commission_percent: 10, commission_piastres: commission,
                         starts_at: starts_at, ends_at: starts_at + 30.days)
  end

  def make_payment(sub, amount:, status: "paid", paid_at: NOW)
    Payment.create!(client_id: sub.client_id, purpose: "subscription", subscription_id: sub.id,
                    amount_piastres: amount, provider: "simulated", status: status,
                    paid_at: (status == "paid" ? paid_at : nil))
  end

  def make_ticket(subject, status, last_activity_at: NOW)
    client = make_client("Opener #{subject}")
    SupportTicket.create!(opener_type: "client", opener_id: client.id, topic: "app", subject: subject,
                          status: status, last_activity_at: last_activity_at)
  end

  test "an empty database gives zeros and empty lists" do
    stats = Admin::OverviewStats.call(now: NOW)

    assert_equal({ coaches: 0, providers: 0, coach_approvals: 0, reviews: 0, support: 0, reports: 0 }, stats.attention)
    assert_equal 0, stats.attention_total
    m = stats.month
    assert_equal [ 0, 0, 0, 0, 0, 0, 0 ],
                 [ m.revenue_piastres, m.commission_piastres, m.active_subscriptions, m.started_this_month,
                   m.new_clients, m.approved_coaches, m.approved_providers ]
    assert_empty stats.latest_tickets
    assert_empty stats.waiting
  end

  test "attention counts each queue by its waiting status" do
    make_coach("Pending A", "pending_review")
    make_coach("Pending B", "pending_review")
    make_coach("Approved", "approved")
    Provider.create!(name: "Gym P", kind: "gym", status: "pending_review", profile_submitted_at: NOW)
    Provider.create!(name: "Gym A", kind: "gym", status: "approved")
    coach = make_coach("Reviewed", "approved")
    client = make_client
    CoachReview.create!(coach: coach, client: client, rating: 5, status: "pending", body: "ok")
    CoachReview.create!(coach: coach, client: client, rating: 4, status: "visible", body: "ok")
    make_ticket("Open one", "open")
    make_ticket("Working", "in_progress")
    make_ticket("Answered", "answered")
    make_ticket("Closed", "closed")

    stats = Admin::OverviewStats.call(now: NOW)

    assert_equal({ coaches: 2, providers: 1, coach_approvals: 0, reviews: 1, support: 2, reports: 0 }, stats.attention)
    assert_equal 6, stats.attention_total
  end

  test "revenue this month is paid payments this month net of refunds" do
    coach = make_coach("Coach", "approved")
    kept = make_sub(coach, make_client, commission: 10_000)
    make_payment(kept, amount: 100_000)
    refunded = make_sub(coach, make_client, commission: 8_000)
    p = make_payment(refunded, amount: 80_000)
    PaymentRefund.create!(payment: p, amount_piastres: 40_000, reason: "Partly", admin_user_id: AdminUser.create!(
      email: "a@coachna.app", name: "A", password: "Secret123").id)
    old = make_sub(coach, make_client)
    make_payment(old, amount: 70_000, paid_at: CAIRO.local(2026, 11, 30, 23, 0))
    make_payment(make_sub(coach, make_client), amount: 60_000, status: "failed")
    make_payment(make_sub(coach, make_client), amount: 60_000, status: "pending")

    m = Admin::OverviewStats.call(now: NOW).month

    assert_equal 100_000 + 40_000, m.revenue_piastres
    assert_equal 10_000 + 4_000, m.commission_piastres
  end

  test "this month uses the Cairo calendar month" do
    coach = make_coach("Coach", "approved")
    client = make_client
    # 23:30 UTC on 30 Nov is 01:30 on 1 Dec in Cairo.
    make_payment(make_sub(coach, client), amount: 50_000, paid_at: Time.utc(2026, 11, 30, 23, 30))

    assert_equal 50_000, Admin::OverviewStats.call(now: NOW).month.revenue_piastres
  end

  test "month counts subscriptions, new clients and approvals" do
    coach = make_coach("Coach", "approved")
    make_coach("Other approved", "approved")
    make_coach("Pending", "pending_review")
    Provider.create!(name: "Gym A", kind: "gym", status: "approved")
    old_client = make_client("Old", created_at: CAIRO.local(2026, 11, 20))
    new_client = make_client("New")
    make_sub(coach, old_client, starts_at: CAIRO.local(2026, 11, 15))
    make_sub(coach, new_client, starts_at: CAIRO.local(2026, 12, 2))
    make_sub(coach, new_client, status: "ended", starts_at: CAIRO.local(2026, 12, 3))

    m = Admin::OverviewStats.call(now: NOW).month

    assert_equal 2, m.active_subscriptions
    assert_equal 1, m.started_this_month
    assert_equal 1, m.new_clients
    assert_equal 2, m.approved_coaches
    assert_equal 1, m.approved_providers
  end

  test "latest tickets are the five most recently active waiting tickets" do
    6.times { |i| make_ticket("Ticket #{i}", "open", last_activity_at: NOW - i.hours) }
    make_ticket("Answered newest", "answered", last_activity_at: NOW + 1.minute)

    subjects = Admin::OverviewStats.call(now: NOW).latest_tickets.map(&:subject)

    assert_equal [ "Ticket 0", "Ticket 1", "Ticket 2", "Ticket 3", "Ticket 4" ], subjects
  end

  test "waiting lists up to five pending coaches and providers, oldest submission first" do
    make_coach("Coach 3d", "pending_review", submitted: NOW - 3.days)
    make_coach("Coach 1d", "pending_review", submitted: NOW - 1.day)
    make_coach("Approved", "approved", submitted: NOW - 9.days)
    Provider.create!(name: "Gym 2d", kind: "gym", status: "pending_review", profile_submitted_at: NOW - 2.days)
    Provider.create!(name: "Gym 5d", kind: "gym", status: "pending_review", profile_submitted_at: NOW - 5.days)
    make_coach("Coach 4d", "pending_review", submitted: NOW - 4.days)
    make_coach("Coach 0d", "pending_review", submitted: NOW - 1.hour)

    waiting = Admin::OverviewStats.call(now: NOW).waiting

    assert_equal [ "Gym 5d", "Coach 4d", "Coach 3d", "Gym 2d", "Coach 1d" ],
                 waiting.map { |w| w.record.respond_to?(:full_name) ? w.record.full_name : w.record.name }
    assert_equal %i[provider coach coach provider coach], waiting.map(&:kind)
  end

  test "a subscription past its end is not counted as active; a gym's is, as before" do
    sub = make_sub(make_coach("Coach", "approved"), make_client, starts_at: CAIRO.local(2026, 12, 2))
    sub.update!(ends_at: NOW - 1.day)
    month = Admin::OverviewStats.call(now: NOW).month
    assert_equal [ 0, 0 ], [ month.active_subscriptions, month.started_this_month ]
    sub.update_columns(partner_type: "gym")
    assert_equal 1, Admin::OverviewStats.call(now: NOW).month.active_subscriptions
  end
end
