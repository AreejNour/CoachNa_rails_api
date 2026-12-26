require "test_helper"
require "support/trips"

# What clients paid a private coach or academy, CoachNa's commission and the share: the owner's only.
class ProviderApp::PaymentsControllerTest < ActionDispatch::IntegrationTest
  include Trips
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze
  # GET /provider/payments with a single, a package and a group payment, measured before quick book link M2 (2026-12-25).
  PAYMENTS_PAGE_TRIPS = 12

  setup do
    @academy = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved")
    @owner = member(@academy, "Owner", "+201012364099", is_owner: true)
    @sara = member(@academy, "Sara", "+201012364001")
    @package = ProviderPackage.create!(sport_id: sport_id("swimming"), provider: @academy, name: "Group swim", duration_days: 30, price_piastres: 120_000, session_count: 8, booking_type: "group")
    @seq = 0
  end

  def member(provider, name, phone, **more) = GymUser.create!(provider: provider, name: name, phone: phone, password_hash: HASH, status: "active", **more)
  def auth(user) = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(user.id)}" }
  def data = response.parsed_body["data"]
  def summary = data["summary"]

  def pay(amount: 120_000, commission: 18_000, at: 1.day.ago, package: @package, name: "Mona Ali", sub: {}, **more)
    @seq += 1
    client = Client.create!(phone: format("+2010996%05d", @seq), password_hash: HASH, full_name: name)
    subscription = Subscription.create!({ client_id: client.id, partner_type: "training", provider_id: @academy.id, provider_package_id: package&.id,
                                          status: "active", price_piastres: amount, commission_percent: 15, commission_piastres: commission,
                                          starts_at: at, ends_at: at + 30.days, sessions_total: package ? 8 : 1 }.merge(sub))
    Payment.create!({ client_id: client.id, purpose: "subscription", subscription_id: subscription.id, amount_piastres: amount,
                      provider: "paymob", status: "paid", paid_at: at }.merge(more))
  end

  def refund(payment, amount)
    admin = AdminUser.find_or_create_by!(email: "money@coachna.app") { _1.assign_attributes(name: "Money", password: "Secret123") }
    PaymentRefund.create!(payment: payment, amount_piastres: amount, reason: "x", admin_user: admin)
    payment.update!(status: "refunded") if amount == payment.amount_piastres
  end

  def list(query = {}, as_user: @owner)
    get "/provider/payments", params: query, headers: auth(as_user)
    (data || {})["payments"]&.map { _1["id"] }
  end

  test "what clients paid, the commission and the share, newest first" do
    old = pay(at: 40.days.ago)
    new = pay(at: 1.day.ago, amount: 160_000, commission: 24_000)
    pay(status: "pending", paid_at: nil)
    pay(status: "failed", paid_at: nil)

    assert_equal [ new.id, old.id ], list
    assert_equal({ "paidPiastres" => 280_000, "commissionPiastres" => 42_000, "sharePiastres" => 238_000, "counted" => 2, "notCounted" => 0, "linkPiastres" => 0 }, summary)
    item = data["payments"].first
    assert_equal [ "Mona", "Group swim", 8, 30, "package", "paid", 160_000, 24_000, 136_000, 15.0 ],
                 item.values_at("clientFirstName", "packageName", "sessions", "days", "kind", "status", "paidPiastres", "commissionPiastres", "sharePiastres", "commissionPercent")
  end

  test "a discount: CoachNa's own leaves everything as without it, the academy's own lowers it" do
    admin = AdminUser.create!(email: "promo@coachna.app", name: "Promo", password: "Secret123")
    ours = PromoCode.create!(created_by_admin_id: admin.id, code: "OURS", kind: "percent", value: 20, funded_by: "platform")
    theirs = PromoCode.new(created_by_admin_id: admin.id, code: "THEIRS", kind: "percent", value: 20, funded_by: "coach").tap { _1.save!(validate: false) } # codes made before only CoachNa could fund one
    pay(amount: 100_000, commission: -2_000, sub: { promo_code_id: ours.id, discount_piastres: 20_000 })
    list
    assert_equal [ 120_000, 18_000, 102_000 ], summary.values_at("paidPiastres", "commissionPiastres", "sharePiastres")
    pay(amount: 100_000, commission: 18_000, sub: { promo_code_id: theirs.id, discount_piastres: 20_000 })
    list
    assert_equal [ 220_000, 36_000, 184_000 ], summary.values_at("paidPiastres", "commissionPiastres", "sharePiastres")
  end

  test "refunds: part of one counts what was kept, a whole one and one waiting are listed but not counted" do
    part = pay(at: 1.day.ago)
    whole = pay(at: 2.days.ago)
    waiting = pay(at: 3.days.ago, refund_needed_at: Time.current)
    refund(part, 60_000)
    refund(whole, 120_000)

    assert_equal [ part.id, whole.id, waiting.id ], list
    assert_equal({ "paidPiastres" => 60_000, "commissionPiastres" => 9_000, "sharePiastres" => 51_000, "counted" => 1, "notCounted" => 2, "linkPiastres" => 0 }, summary)
    assert_equal [ [ "partly_refunded", 51_000, 60_000 ], [ "refunded", 102_000, 120_000 ], [ "being_refunded", 102_000, 0 ] ],
                 data["payments"].map { _1.values_at("status", "sharePiastres", "refundedPiastres") }
  end

  test "filters: dates, package or one session, paid or refunded" do
    a = pay(at: 1.day.ago)
    b = pay(at: 10.days.ago, package: nil)
    c = pay(at: 20.days.ago)
    refund(c, 120_000)
    { { kind: "package" } => [ a, c ], { kind: "single" } => [ b ], { status: "paid" } => [ a, b ], { status: "refunded" } => [ c ],
      { from: 5.days.ago.iso8601 } => [ a ], { to: 5.days.ago.iso8601 } => [ b, c ] }.each do |query, want|
      assert_equal want.map(&:id), list(query), query.inspect
    end
    [ { kind: "x" }, { status: "x" }, { from: "x" }, { before: "x" } ].each do |query|
      list(query)
      assert_response :bad_request, query.inspect
    end
  end

  test "pages (two paid at the same moment too), with the whole period's sum on the first" do
    at = 2.days.ago.change(usec: 123_456)
    made = [ pay(at: 1.day.ago), *[ pay(at: at), pay(at: at) ].sort_by(&:id).reverse ]
    size = ProviderApp::Payments::PAGE_SIZE
    silence_warnings { ProviderApp::Payments.const_set(:PAGE_SIZE, 2) }
    assert_equal made.first(2).map(&:id), list
    assert_equal 3, summary["counted"]
    assert_equal [ made.last.id ], list({ before: data["nextBefore"] })
    assert_nil data["nextBefore"]
    assert_nil summary
  ensure
    silence_warnings { ProviderApp::Payments.const_set(:PAGE_SIZE, size) }
  end

  test "one bill: a single session says which, and how it was paid" do
    branch = Branch.create!(provider: @academy, name: "Main", status: "active")
    payment = pay(package: nil, method: "card", card_brand: "Visa", card_last4: "1234")
    slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: branch, coach_id: @sara.id, kind: "group", starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 5)
    Booking.create!(client_id: payment.client_id, slot: slot, provider: @academy, subscription_id: payment.subscription_id, status: "booked")

    get "/provider/payments/#{payment.id}", headers: auth(@owner)

    assert_response :ok
    bill = data["payment"]
    assert_equal [ "single", nil, 1, "card" ], bill.values_at("kind", "packageName", "sessions", "method")
    assert_equal [ slot.id, "Main", "Sara" ], bill["session"].values_at("slotId", "branchName", "coachName")
    assert_not_includes response.body, "1234"
  end

  test "nobody else's: another provider, an academy coach, a gym" do
    payment = pay
    other = give_sports(Provider.create!(name: "Other", kind: "trainer", status: "approved"), "tennis")
    boss = member(other, "Boss", "+201012364050", is_owner: true)
    assert_equal [], list(as_user: boss)
    get "/provider/payments/#{payment.id}", headers: auth(boss)
    assert_response :not_found
    [ "/provider/payments", "/provider/payments/#{payment.id}" ].each do |path|
      get path, headers: auth(@sara)
      assert_response :forbidden
    end
    gym = Provider.create!(name: "Gym", kind: "gym", status: "approved")
    get "/provider/payments", headers: auth(member(gym, "Gym", "+201012364051", is_owner: true))
    assert_response :forbidden
  end

  test "a group booking's group payment is one row with how many people it paid for, and counts in the sum" do
    buyer = Client.create!(phone: "+201099900001", password_hash: HASH, full_name: "Omar Adel")
    group = GroupPurchase.create!(buyer_client_id: buyer.id, provider_id: @academy.id, provider_package_id: @package.id, pay_mode: "all",
                                  status: "done", total_piastres: 240_000, language: "en")
    2.times do |i|
      sub = Subscription.create!(client_id: buyer.id, partner_type: "training", provider_id: @academy.id, provider_package_id: @package.id,
                                 status: "active", price_piastres: 120_000, commission_percent: 15, commission_piastres: 18_000,
                                 starts_at: 1.day.ago, ends_at: 29.days.from_now, sessions_total: 8)
      GroupPurchasePerson.create!(group_purchase_id: group.id, position: i, kind: i.zero? ? "me" : "friend", client_id: buyer.id,
                                  subscription_id: sub.id, full_name: "", share_piastres: 120_000, payer: "buyer")
    end
    paid = Payment.create!(client_id: buyer.id, purpose: "group", group_purchase_id: group.id, amount_piastres: 240_000,
                           provider: "paymob", status: "paid", paid_at: 1.hour.ago)

    assert_equal [ paid.id ], list
    row = data["payments"].first
    assert_equal [ "Omar", "Group swim", "package", 240_000, 36_000, 204_000, 2 ],
                 row.values_at("clientFirstName", "packageName", "kind", "paidPiastres", "commissionPiastres", "sharePiastres", "groupPeople")
    assert_equal [ 240_000, 36_000 ], summary.values_at("paidPiastres", "commissionPiastres")
    assert_equal [ paid.id ], list({ kind: "package" })
    assert_equal [], list({ kind: "single" })
    get "/provider/payments/#{paid.id}", headers: auth(@owner)
    assert_response :ok

    # The coach cancelled the friend's session: their share waits for a refund, nothing refunded yet. It is no longer counted.
    group.people.find_by(position: 1).update!(refund_needed_at: Time.current)
    list
    assert_equal [ 120_000, 18_000 ], summary.values_at("paidPiastres", "commissionPiastres")
    assert_equal 120_000, data["payments"].first["paidPiastres"]

    # Refunded in part (attended 2 of 8, 6 given back): the place keeps a quarter of it, commission too.
    group.people.find_by(position: 1).update!(refund_needed_at: nil, refunded_at: Time.current, refunded_piastres: 90_000)
    list
    assert_equal [ 150_000, 22_500 ], summary.values_at("paidPiastres", "commissionPiastres")
  end

  # A group payment of 2 people the buyer paid for; +sources+ are their subscriptions' (nil = the person has none left).
  def pay_group(sources, at: 1.hour.ago)
    @seq += 1
    buyer = Client.create!(phone: format("+2010995%05d", @seq), password_hash: HASH, full_name: "Omar Adel")
    group = GroupPurchase.create!(buyer_client_id: buyer.id, provider_id: @academy.id, provider_package_id: @package.id, pay_mode: "all",
                                  status: "done", total_piastres: 240_000, language: "en")
    sources.each_with_index do |source, i|
      sub = source && Subscription.create!(client_id: buyer.id, partner_type: "training", provider_id: @academy.id, provider_package_id: @package.id,
                                           status: "active", price_piastres: 120_000, commission_percent: 15, commission_piastres: 18_000,
                                           starts_at: 1.day.ago, ends_at: 29.days.from_now, sessions_total: 8, source: source)
      GroupPurchasePerson.create!(group_purchase_id: group.id, position: i, kind: i.zero? ? "me" : "friend", client_id: buyer.id,
                                  subscription_id: sub&.id, full_name: "", share_piastres: 120_000, payer: "buyer")
    end
    Payment.create!(client_id: buyer.id, purpose: "group", group_purchase_id: group.id, amount_piastres: 240_000,
                    provider: "paymob", status: "paid", paid_at: at)
  end

  def sources = data["payments"].to_h { [ _1["id"], _1["source"] ] }

  # Quick book link M2, Task 4: every payment says whether it was bought on the place's booking link ("Via link") or in the app.
  test "a single and a package payment take their subscription's source, the bill too" do
    link = pay(package: nil, at: 1.day.ago, sub: { source: "booking_link" })
    app = pay(at: 2.days.ago)

    list
    assert_equal({ link.id => "booking_link", app.id => "app" }, sources)
    get "/provider/payments/#{link.id}", headers: auth(@owner)
    assert_equal "booking_link", data["payment"]["source"]
    get "/provider/payments/#{app.id}", headers: auth(@owner)
    assert_equal "app", data["payment"]["source"]
  end

  test "a group payment takes its first buyer-paid person's source, app when nobody's subscription is left" do
    link = pay_group([ nil, "booking_link" ], at: 1.hour.ago)
    app = pay_group([ "app", "app" ], at: 2.hours.ago)
    gone = pay_group([ nil, nil ], at: 3.hours.ago)

    list
    assert_equal({ link.id => "booking_link", app.id => "app", gone.id => "app" }, sources)
    get "/provider/payments/#{link.id}", headers: auth(@owner)
    assert_equal "booking_link", data["payment"]["source"]
  end

  test "the sum says how much of the share came through the booking link, counted payments only" do
    pay(at: 1.day.ago, sub: { source: "booking_link" })             # share 102,000
    pay(at: 2.days.ago)                                              # app: not in it
    refund(pay(at: 3.days.ago, sub: { source: "booking_link" }), 120_000) # refunded whole: not counted
    pay(at: 4.days.ago, sub: { source: "booking_link" }, refund_needed_at: Time.current) # waiting for a refund: not counted
    pay_group([ "booking_link", "booking_link" ])                    # share 204,000

    list
    assert_equal 306_000, summary["linkPiastres"]
    assert_equal 408_000, summary["sharePiastres"]
  end

  test "the payments page sends the same number of statements as before the source was added" do
    pay(package: nil, at: 1.day.ago, sub: { source: "booking_link" })
    pay(at: 2.days.ago)
    pay_group([ "booking_link", "app" ])

    sent = trips { list }
    assert_response :ok
    assert_equal PAYMENTS_PAGE_TRIPS, sent.size, sent.join("\n")
  end

  # RES-09: a group that bought one session (no package): its people's subscriptions hold the bookings.
  def pay_group_single(people, slot)
    @seq += 1
    buyer = Client.create!(phone: format("+2010994%05d", @seq), password_hash: HASH, full_name: "Omar Adel")
    group = GroupPurchase.create!(buyer_client_id: buyer.id, provider_id: @academy.id, provider_package_id: nil, pay_mode: "all",
                                  status: "done", total_piastres: 60_000 * people, language: "en")
    people.times do |i|
      # A friend is a client of their own; the buyer pays for everyone.
      person = i.zero? ? buyer : Client.create!(phone: format("+2010993%02d%03d", @seq, i), password_hash: HASH, full_name: "Friend #{i}")
      sub = Subscription.create!(client_id: person.id, partner_type: "training", provider_id: @academy.id, provider_package_id: nil,
                                 status: "active", price_piastres: 60_000, commission_percent: 15, commission_piastres: 9_000,
                                 starts_at: 1.day.ago, ends_at: 29.days.from_now, sessions_total: 1)
      GroupPurchasePerson.create!(group_purchase_id: group.id, position: i, kind: i.zero? ? "me" : "friend", client_id: person.id,
                                  subscription_id: sub.id, full_name: "", share_piastres: 60_000, payer: "buyer")
      Booking.create!(client_id: person.id, slot: slot, provider: @academy, subscription_id: sub.id, status: "booked")
    end
    Payment.create!(client_id: buyer.id, purpose: "group", group_purchase_id: group.id, amount_piastres: 60_000 * people,
                    provider: "paymob", status: "paid", paid_at: 1.hour.ago)
  end

  test "a group bill for one session says which session, as a single person's does; a group package's has none" do
    branch = Branch.create!(provider: @academy, name: "B4 Zamalek", status: "active")
    slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: branch, coach_id: @sara.id, kind: "group",
                               starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 5)
    single = pay_group_single(2, slot)

    get "/provider/payments/#{single.id}", headers: auth(@owner)
    assert_response :ok
    assert_equal "single", data["payment"]["kind"]
    assert_equal [ slot.id, "B4 Zamalek", "Sara" ], data["payment"]["session"]&.values_at("slotId", "branchName", "coachName")

    package = pay_group([ "app", "app" ])
    get "/provider/payments/#{package.id}", headers: auth(@owner)
    assert_response :ok
    assert_nil data["payment"]["session"]
  end

  test "a group bill finds its session in one statement, whatever the group's size" do
    branch = Branch.create!(provider: @academy, name: "Main", status: "active")
    slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: branch, coach_id: @sara.id, kind: "group",
                               starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 9)
    two = pay_group_single(2, slot)
    four = pay_group_single(4, slot)
    session_trips = ->(payment) { trips { get "/provider/payments/#{payment.id}", headers: auth(@owner) }.grep(/session_slots/) }

    assert_equal 1, session_trips.call(two).size
    assert_equal 1, session_trips.call(four).size
  end
end
