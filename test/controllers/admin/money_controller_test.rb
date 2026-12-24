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

  def cancelled_slot_for(payment, by_admin:, reason:)
    provider = Provider.find(payment.subscription.provider_id)
    branch = Branch.create!(provider: provider, name: "Main", status: "active")
    slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: provider, branch: branch, kind: "private", starts_at: 2.days.from_now,
                               ends_at: 2.days.from_now + 1.hour, capacity: 1, status: "cancelled",
                               cancelled_at: Time.current, cancel_reason: reason, cancelled_by_admin: by_admin)
    Booking.create!(client_id: payment.client_id, slot: slot, provider: provider, subscription_id: payment.subscription_id,
                    party_size: 1, status: "booked")
  end

  test "why column names who cancelled the session and the reason, and the refund form is pre-filled" do
    sign_in
    by_coach = training_payment(refund_needed_at: Time.current)
    by_coach.update!(provider_ref: "tx-1")
    cancelled_slot_for(by_coach, by_admin: false, reason: "Coach <b>sick</b>")
    by_admin = training_payment(refund_needed_at: Time.current)
    cancelled_slot_for(by_admin, by_admin: true, reason: nil)
    late = training_payment(refund_needed_at: Time.current)

    get admin_money_path
    assert_response :ok
    doc = Nokogiri::HTML(@response.body)
    assert_includes @response.body, "<th>Why</th>"
    cells = doc.css("td").map { _1.text.squish }
    assert_includes cells, "Session cancelled by coach Coach <b>sick</b>"
    assert_includes cells, "Session cancelled by admin"
    assert_includes cells, "Paid after the seat was gone"
    assert_not_includes @response.body, "Coach <b>sick</b>"
    form = doc.at_css("form[action='#{admin_payment_refunds_path(by_coach)}']")
    assert form, "refund form for the cancelled-session payment"
    assert_equal "200.00", form.at_css("input[name=amount_egp]")["value"]
    assert_equal "Session cancelled", form.at_css("textarea[name=reason]").text.strip
    assert_equal admin_money_path, form.at_css("input[name=return_to]")["value"]
    assert_nil doc.at_css("form[action='#{admin_payment_refunds_path(late)}']")
  end

  test "why column says the coach changed the session when the client left it or gave it back" do
    sign_in
    [ [ true, "The coach changed the session and the client gave it back" ], [ nil, "The coach moved the session to a time the client couldn't come" ] ].each do |returned, text|
      payment = training_payment(refund_needed_at: Time.current)
      cancelled_slot_for(payment, by_admin: false, reason: nil)
      SessionSlot.joins(:bookings).find_by(bookings: { subscription_id: payment.subscription_id }).update!(status: "open", cancelled_at: nil)
      Booking.find_by(subscription_id: payment.subscription_id)
             .update!(status: "cancelled", cancelled_by: "staff", cancelled_at: Time.current, left_session: { startsAt: Time.current.iso8601, returned: returned }.compact)
      get admin_money_path
      assert_includes Nokogiri::HTML(@response.body).css("td").map { _1.text.squish }, text
    end
  end

  test "why column says Session cancelled by client for a payment flagged by a client cancel, with the refund form" do
    sign_in
    flagged = training_payment(refund_needed_at: Time.current)
    flagged.update!(provider_ref: "tx-9")
    provider = Provider.find(flagged.subscription.provider_id)
    branch = Branch.create!(provider: provider, name: "Main", status: "active")
    slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: provider, branch: branch, kind: "private", starts_at: 2.days.from_now,
                               ends_at: 2.days.from_now + 1.hour, capacity: 1, status: "open")
    Booking.create!(client_id: flagged.client_id, slot: slot, provider: provider, subscription_id: flagged.subscription_id,
                    party_size: 1, status: "cancelled", cancelled_by: "client", cancelled_at: Time.current)
    late = training_payment(refund_needed_at: Time.current)

    get admin_money_path
    doc = Nokogiri::HTML(@response.body)
    cells = doc.css("td").map { _1.text.squish }
    assert_includes cells, "Session cancelled by client"
    assert_includes cells, "Paid after the seat was gone"
    assert doc.at_css("form[action='#{admin_payment_refunds_path(flagged)}']"), "refund form for the client-cancelled payment"
    assert_nil doc.at_css("form[action='#{admin_payment_refunds_path(late)}']")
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

  # The same client's two paid payments; the first is flagged as possibly paid twice.
  def possible_double
    late = training_payment(subscription_status: "active")
    other = training_payment(subscription_status: "active")
    other.subscription.update!(client_id: late.client_id, provider_id: late.subscription.provider_id)
    other.update!(client_id: late.client_id, provider_ref: "777002")
    late.update!(possible_double_of: other.id, provider_ref: "777001")
    [ late, other ]
  end

  test "a possible double payment shows both payments and still counts as income" do
    sign_in
    late, = possible_double

    get admin_money_path
    assert_response :ok
    card = Nokogiri::HTML(@response.body).at_css("#possible-doubles")
    assert_includes card.text, "Possible double payment"
    assert_includes card.text, "Single Client"
    assert_includes card.text, "777001"
    assert_includes card.text, "777002"
    assert card.at_css("a[href='#{admin_client_path(late.client_id)}']")
    refute_includes @response.body, "Refund needed"

    get admin_client_path(late.client_id)
    assert_equal 2, Nokogiri::HTML(@response.body).css(".pill").count { _1.text == "Possible double payment" }, "row + pop-up of the flagged one"
  end

  test "'Not a double' clears the flag and changes nothing else" do
    sign_in
    late, other = possible_double

    2.times { post admin_money_not_double_path(late) }
    assert_redirected_to admin_money_path
    assert_nil late.reload.possible_double_of
    assert_equal %w[paid paid], [ late.status, other.reload.status ]
    get admin_money_path
    refute_includes @response.body, "Possible double payment"
  end

  test "'Not a double' needs a signed-in admin" do
    late, = possible_double
    post admin_money_not_double_path(late)
    assert_redirected_to admin_login_path
    assert late.reload.possible_double?
  end

  test "a double is not listed once either payment is refunded" do
    sign_in
    _, other = possible_double
    other.update!(status: "refunded")
    get admin_money_path
    refute_includes @response.body, "Possible double payment"
  end

  test "training income has its own table, and is never called owed" do
    sign_in
    paid_sub(coach_name: "Mona Coach", gross: 50_000, commission: 5_000)
    training_payment(subscription_status: "active")

    get admin_money_path
    doc = Nokogiri::HTML(@response.body)
    assert_equal [ "EGP 700.00", "EGP 70.00", "EGP 450.00" ], doc.css(".stats .stat .num").map { _1.text.strip }
    card = doc.at_css("#training-income")
    assert_equal [ "Padel House", "EGP 200.00", "EGP 20.00", "EGP 180.00" ], card.css("tbody td").first(4).map { _1.text.squish.delete_suffix(" Private coach") }
    assert_no_match(/owed/i, card.text)
    assert_match(/on hold/, card.text)
    assert_not_includes @response.body, "No paid subscriptions yet"
  end

  test "only training sold: no 'No paid subscriptions yet'" do
    sign_in
    training_payment(subscription_status: "active")
    get admin_money_path
    assert_not_includes @response.body, "No paid subscriptions yet"
    assert_includes @response.body, "Padel House"
  end

  test "every refund-needed payment says why and can be refunded here, also a nutrition one" do
    sign_in
    late = training_payment(refund_needed_at: Time.current)
    late.update!(provider_ref: "tx-late")
    first = paid_sub(coach_name: "Mona Coach", gross: 50_000, commission: 5_000)
    first.update!(refund_needed_at: Time.current, provider: "paymob", provider_ref: "tx-first")
    first.subscription.update!(status: "payment_failed")
    second = paid_sub(coach_name: "Hana Coach", gross: 40_000, commission: 4_000)
    second.subscription.update!(client_id: first.client_id)
    over = paid_sub(coach_name: "Lina Coach", gross: 30_000, commission: 3_000)
    over.update!(refund_needed_at: Time.current, provider: "paymob", provider_ref: "tx-over")
    over.subscription.update!(status: "cancelled")

    get admin_money_path
    rows = Nokogiri::HTML(@response.body).css("#refund-needed tbody tr").to_h { |tr| [ tr.text[/tx-\w+/], tr ] }
    assert_includes rows["tx-late"].text, "Paid after the seat was gone"
    assert_includes rows["tx-first"].text, "The client already had another coach's plan when it was paid"
    assert_includes rows["tx-first"].text, "Mona Coach"
    assert_includes rows["tx-over"].text, "Paid after the subscription was closed"
    { "tx-late" => late, "tx-first" => first, "tx-over" => over }.each do |ref, payment|
      assert rows[ref].at_css("form[action='#{admin_payment_refunds_path(payment)}']"), ref
    end
    assert_not_equal "Session cancelled", rows["tx-first"].at_css("textarea[name=reason]").text.strip
  end

  test "Download CSV gives the provider rows the page shows, with a totals line" do
    sign_in
    swim = Provider.create!(name: "Swim, Academy", kind: "academy", status: "approved")
    client = Client.create!(full_name: "Csv Client", phone: "+201577700001", password_hash: "h")
    sub = Subscription.create!(client: client, partner_type: "training", provider_id: swim.id, status: "active", price_piastres: 60_000,
                               commission_percent: 10, commission_piastres: 6_000, starts_at: Time.current, ends_at: 30.days.from_now)
    Payment.create!(client_id: client.id, purpose: "subscription", subscription_id: sub.id, amount_piastres: 60_000,
                    provider: "paymob", status: "paid", paid_at: Time.current)

    get "/admin/money.csv"
    assert_response :ok
    assert_equal "text/csv", response.media_type
    assert_match(/attachment; filename="tamareeno-money-\d{4}-\d{2}-\d{2}\.csv"/, response.headers["Content-Disposition"])
    lines = response.body.lines.map(&:chomp)
    assert_equal "Provider,Kind,Paid (EGP),Tamareeno (EGP),Provider share (EGP),Payments", lines[0]
    assert_includes lines, %("Swim, Academy",academy,600.00,60.00,540.00,1)
    assert_match(/\ATotal,,600\.00,60\.00,540\.00,1\z/, lines.last)

    get "/admin/money"
    assert_select "a[href='/admin/money.csv']", /Download CSV/
  end

  test "a place name that starts like a formula is kept as text in the CSV" do
    sign_in
    place = Provider.create!(name: "=HYPERLINK(\"http://x\")", kind: "academy", status: "approved")
    client = Client.create!(full_name: "Csv Client 2", phone: "+201577700002", password_hash: "h")
    sub = Subscription.create!(client: client, partner_type: "training", provider_id: place.id, status: "active", price_piastres: 10_000,
                               commission_percent: 10, commission_piastres: 1_000, starts_at: Time.current, ends_at: 30.days.from_now)
    Payment.create!(client_id: client.id, purpose: "subscription", subscription_id: sub.id, amount_piastres: 10_000,
                    provider: "paymob", status: "paid", paid_at: Time.current)

    get "/admin/money.csv"
    row = CSV.parse(response.body).find { _1[0].to_s.include?("HYPERLINK") }
    assert_equal "'=HYPERLINK(\"http://x\")", row[0]
  end

  # Owner decisions 2026-12-24 (buttons A): This month (opens on it), Last month, Pick dates up to 3 months; the CSV follows.
  def period_payment(name, paid_at)
    place = Provider.create!(name: name, kind: "academy", status: "approved")
    client = Client.create!(full_name: "P #{name}", phone: "+2015777#{rand(10_000..99_999)}", password_hash: "h")
    sub = Subscription.create!(client: client, partner_type: "training", provider_id: place.id, status: "active", price_piastres: 10_000,
                               commission_percent: 10, commission_piastres: 1_000, starts_at: paid_at, ends_at: paid_at + 30.days)
    Payment.create!(client_id: client.id, purpose: "subscription", subscription_id: sub.id, amount_piastres: 10_000,
                    provider: "paymob", status: "paid", paid_at: paid_at)
  end

  def csv_names(params = {})
    get "/admin/money.csv", params: params
    CSV.parse(response.body).drop(1).map(&:first)
  end

  test "Money opens on this month; Last month and picked dates show those payments, and the CSV follows" do
    sign_in
    month = Time.current.in_time_zone(PromoCode::TIME_ZONE).beginning_of_month
    period_payment("Now Academy", month + 1.hour)
    period_payment("Before Academy", month - 10.days)
    period_payment("Long Ago Academy", month - 5.months)

    get "/admin/money"
    assert_select "a[href*='period=last_month']", /Last month/
    assert_select "a[href*='period=dates']", /Pick dates/
    assert_includes csv_names, "Now Academy"
    assert_not_includes csv_names, "Before Academy"
    assert_equal [ "Before Academy" ], csv_names(period: "last_month") & [ "Now Academy", "Before Academy", "Long Ago Academy" ]

    from = (month - 2.months).to_date
    to = month.to_date
    names = csv_names(period: "dates", from: from.iso8601, to: to.iso8601)
    assert_includes names, "Before Academy"
    assert_not_includes names, "Long Ago Academy"
    get "/admin/money", params: { period: "dates", from: from.iso8601, to: to.iso8601 }
    assert_select "form.period-dates input[type=date][name=from][value=?]", from.iso8601
    get "/admin/money", params: { period: "last_month" }
    assert_select "a[href=?]", "/admin/money.csv?period=last_month", text: /Download CSV/
  end

  test "picked dates longer than 3 months are refused and the page stays on this month" do
    sign_in
    month = Time.current.in_time_zone(PromoCode::TIME_ZONE).beginning_of_month
    period_payment("Long Ago Academy", month - 5.months)
    get "/admin/money", params: { period: "dates", from: (month - 6.months).to_date.iso8601, to: month.to_date.iso8601 }
    assert_select ".flash.alert", /up to 3 months/
    today = Time.current.in_time_zone(PromoCode::TIME_ZONE).to_date
    assert_select "form.period-dates input[name=from][value=?]", month.to_date.iso8601
    assert_select "form.period-dates input[name=to][value=?]", today.iso8601
    assert_not_includes csv_names(period: "dates", from: (month - 6.months).to_date.iso8601, to: month.to_date.iso8601), "Long Ago Academy"
  end
end
