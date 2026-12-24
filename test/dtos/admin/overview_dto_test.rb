require "test_helper"

# The Overview's numbers from loaded rows, without the database (plan 2026-12-24-admin-overview-data.md).
class Admin::OverviewDtoTest < ActiveSupport::TestCase
  ZONE = "Africa/Cairo"
  NOW = Time.find_zone(ZONE).local(2026, 12, 16, 15, 0)
  MONTH = NOW.beginning_of_month

  def pay(at, amount, commission: 0, refunded: 0, provider: nil, name: nil)
    { "paid_at" => at.utc.iso8601(6), "amount_piastres" => amount, "commission_piastres" => commission,
      "refunded_piastres" => refunded, "provider_id" => provider, "provider_name" => name }
  end

  def loaded(payments: [], group: [], last_month: 0, today: nil, next_sessions: [], oldest: {})
    Admin::OverviewContext::Loaded.new(
      payments: payments, group_payments: group, last_month_piastres: last_month,
      today: today || { "sessions" => 0, "seats" => 0, "cancelled" => 0 }, next_sessions: next_sessions,
      oldest: { "providers" => nil, "support" => nil, "coach_approvals" => nil }.merge(oldest)
    )
  end

  def dto(**kw) = Admin::OverviewDto.new(loaded(**kw), now: NOW, month_start: MONTH, period: kw.fetch(:period, :month))

  test "month totals are net of refunds the way the Money page counts them" do
    d = dto(payments: [ pay(MONTH + 1.day, 10_000, commission: 1_000),
                        pay(MONTH + 2.days, 6_000, commission: 600, refunded: 3_000),
                        pay(MONTH - 3.days, 99_000, commission: 9_000) ],
            group: [ { "paid_at" => (MONTH + 3.days).utc.iso8601, "gross" => 2_000, "commission" => 200, "provider_id" => "p", "provider_name" => "P" } ])
    assert_equal 10_000 + 3_000 + 2_000, d.month_revenue_piastres
    assert_equal 1_000 + 300 + 200, d.month_commission_piastres
  end

  test "one bar per Cairo day from the month's first day to today, each payment on its own day" do
    late = Time.find_zone(ZONE).local(2026, 12, 2, 23, 30)
    d = dto(payments: [ pay(late, 5_000), pay(late + 1.hour, 7_000), pay(MONTH, 1_000) ])
    assert_equal 16, d.days.size
    assert_equal [ Date.new(2026, 12, 1), 1_000, 1 ], d.days[0].values_at(:date, :piastres, :payments)
    assert_equal [ Date.new(2026, 12, 2), 5_000, 1 ], d.days[1].values_at(:date, :piastres, :payments)
    assert_equal [ Date.new(2026, 12, 3), 7_000, 1 ], d.days[2].values_at(:date, :piastres, :payments)
    assert d.days.last[:today]
  end

  test "the 7-day chart reaches back into last month" do
    now = Time.find_zone(ZONE).local(2026, 12, 3, 10, 0)
    d = Admin::OverviewDto.new(loaded(payments: [ pay(Time.find_zone(ZONE).local(2026, 11, 28, 9, 0), 4_000) ]),
                               now: now, month_start: now.beginning_of_month, period: :week)
    assert_equal 7, d.days.size
    assert_equal Date.new(2026, 11, 27), d.days.first[:date]
    assert_equal 4_000, d.days.find { _1[:date] == Date.new(2026, 11, 28) }[:piastres]
  end

  test "change against last month, nothing when last month had no income" do
    assert_equal 18, dto(payments: [ pay(MONTH + 1.day, 11_800) ], last_month: 10_000).change_percent
    assert_equal(-50, dto(payments: [ pay(MONTH + 1.day, 5_000) ], last_month: 10_000).change_percent)
    assert_nil dto(payments: [ pay(MONTH + 1.day, 5_000) ], last_month: 0).change_percent
  end

  test "top earners are this month's places, biggest first, at most four" do
    rows = %w[a b c d e].each_with_index.map { |id, i| pay(MONTH + 1.day, (i + 1) * 1_000, provider: id, name: id.upcase) }
    rows << pay(MONTH + 2.days, 9_000) << pay(MONTH - 1.day, 50_000, provider: "a", name: "A")
    top = dto(payments: rows).top_earners
    assert_equal %w[E D C B], top.map { _1[:name] }
    assert_equal 5_000, top.first[:piastres]
  end

  test "today's counts and the next sessions" do
    d = dto(today: { "sessions" => 18, "seats" => 64, "cancelled" => 2 },
            next_sessions: [ { "id" => "s1", "starts_at" => (NOW + 1.hour).utc.iso8601, "booked_count" => 6, "capacity" => 8,
                               "provider_id" => "p", "provider_name" => "Nile Swim", "branch_name" => "Zamalek", "coach_name" => "Mahmoud" } ])
    assert_equal({ sessions: 18, seats: 64, cancelled: 2 }, d.today)
    assert_equal [ "Nile Swim", "4:00 pm", "Mahmoud", 6, 8, false ],
                 d.next_sessions.first.values_at(:provider_name, :time, :coach_name, :booked, :capacity, :full)
  end

  test "how many days the oldest item of each queue has waited" do
    d = dto(oldest: { "providers" => (NOW - 14.days).utc.iso8601, "support" => (NOW - 2.hours).utc.iso8601 })
    assert_equal({ providers: 14, support: 0, coach_approvals: nil }, d.waited_days)
  end
end
