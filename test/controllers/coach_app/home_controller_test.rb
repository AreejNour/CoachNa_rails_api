require "test_helper"

class CoachApp::HomeControllerTest < ActionDispatch::IntegrationTest
  setup do
    @coach = Coach.create!(phone: "+201012348001", password_hash: "h", full_name: "Coach Mona", status: "approved")
    @seq = 0
    @package = package("Monthly", 50_000)
  end

  def auth = { "Authorization" => "Bearer #{CoachApp::AccessToken.sign(@coach.id)}" }
  def data = response.parsed_body["data"]
  def home = (get("/coach/home", headers: auth); assert_response(:ok); data)

  def package(name, price, coach: @coach)
    coach.coach_packages.create!(name: name, price_piastres: price, duration_days: 30, includes: [ "x" ])
  end

  def client(name)
    @seq += 1
    Client.create!(phone: format("+2010123482%02d", @seq), password_hash: "h", full_name: name)
  end

  def sub(name, status:, created: 1.day.ago, answered: nil, ends: 20.days.from_now, pkg: @package, coach: @coach)
    Subscription.create!(client_id: client(name).id, coach_id: coach.id, package_id: pkg.id, status: status,
                         price_piastres: pkg.price_piastres, commission_percent: 10,
                         commission_piastres: pkg.price_piastres / 10, starts_at: created, ends_at: ends,
                         questionnaire_submitted_at: answered, created_at: created)
  end

  def pay(subscription, at: Time.current, status: "paid")
    Payment.create!(client_id: subscription.client_id, purpose: "subscription", subscription_id: subscription.id,
                    amount_piastres: subscription.price_piastres, provider: "simulated", status: status,
                    paid_at: status == "paid" ? at : nil)
  end

  def client_message(subscription, at: 1.minute.ago, read_at: nil)
    conversation = Conversation.create!(subscription_id: subscription.id, last_message_at: at,
                                        coach_last_read_at: read_at)
    Message.create!(conversation_id: conversation.id, sender_type: "client", sender_id: subscription.client_id,
                    body: "hi", sent_at: at)
  end

  test "needs a token" do
    get "/coach/home"
    assert_response :unauthorized
  end

  test "a brand-new coach gets zeros, empty lists and no best seller" do
    assert_equal({
      "plansToWrite" => { "count" => 0, "next" => nil, "otherNames" => [] },
      "unreadChats" => { "count" => 0, "names" => [] },
      "activeClients" => 0,
      "dueToYouPiastres" => 0,
      "newClients" => [],
      "bestSeller" => nil,
      "endingSoon" => []
    }, home)
  end

  test "plans to write: the oldest answered client waiting for a plan is next, the rest by name list" do
    sub("Omar Ali", status: "awaiting_plan", answered: 1.hour.ago)
    first = sub("Nour Hassan", status: "awaiting_plan", answered: 2.days.ago)
    sub("Laila Samir", status: "awaiting_plan", answered: 1.day.ago)
    sub("Still Answering", status: "awaiting_questionnaire")
    sub("Unpaid Uma", status: "pending_payment")

    plans = home["plansToWrite"]
    assert_equal 3, plans["count"]
    assert_equal({ "subscriptionId" => first.id, "clientId" => first.client_id, "clientName" => "Nour Hassan",
                   "answeredAt" => first.questionnaire_submitted_at.iso8601 }, plans["next"])
    assert_equal [ "Laila Samir", "Omar Ali" ], plans["otherNames"]
  end

  test "unread chats count conversations with client messages after the coach's read cursor" do
    client_message(sub("Nour Hassan", status: "active"))
    client_message(sub("Omar Ali", status: "active"), at: 2.hours.ago, read_at: 1.hour.ago)
    client_message(sub("Laila Samir", status: "active"), at: 1.hour.ago, read_at: 2.hours.ago)

    assert_equal({ "count" => 2, "names" => [ "Nour Hassan", "Laila Samir" ] }, home["unreadChats"])
  end

  test "unread chats ignore training conversations" do
    provider = Provider.create!(name: "Acme Academy", kind: "academy", status: "approved")
    training = Conversation.create!(kind: "training", client_id: client("Tara Training").id, provider_id: provider.id,
                                    last_message_at: 1.minute.ago)
    Message.create!(conversation_id: training.id, sender_type: "client", sender_id: training.client_id,
                    body: "hi", sent_at: 1.minute.ago)
    client_message(sub("Nour Hassan", status: "active"))

    assert_equal({ "count" => 1, "names" => [ "Nour Hassan" ] }, home["unreadChats"])
  end

  test "active clients is the Clients screen's count and due to you is the Earnings net" do
    a = sub("Nour Hassan", status: "active")
    b = sub("Omar Ali", status: "awaiting_plan", answered: 1.day.ago)
    sub("Laila Samir", status: "awaiting_questionnaire")
    sub("Ended Ed", status: "expired")
    sub("Unpaid Uma", status: "pending_payment")
    pay(a)
    pay(b)

    get "/coach/clients", headers: auth
    clients_count = data["clients"].size
    get "/coach/earnings", headers: auth
    net = data["summary"]["netPiastres"]

    result = home
    assert_equal 3, clients_count
    assert_equal clients_count, result["activeClients"]
    assert_equal 90_000, net
    assert_equal net, result["dueToYouPiastres"]
  end

  test "due to you is net of refunds, like Earnings" do
    paid = sub("Nour Hassan", status: "active")
    payment = pay(paid)
    admin = AdminUser.create!(email: "home-refund@coachna.app", name: "A", password: "Secret123")
    PaymentRefund.create!(payment_id: payment.id, amount_piastres: 25_000, admin_user_id: admin.id,
                          provider_ref: "r1", reason: "x")

    result = home
    get "/coach/earnings", headers: auth
    assert_equal data["summary"]["netPiastres"], result["dueToYouPiastres"]
    assert_equal 22_500, result["dueToYouPiastres"]
  end

  test "new clients: the latest 3 current subscriptions from the last 30 days, with app statuses" do
    sub("Old Olga", status: "active", created: 31.days.ago)
    sub("Unpaid Uma", status: "pending_payment", created: 1.minute.ago)
    a = sub("Answering Amr", status: "awaiting_questionnaire", created: 1.hour.ago)
    b = sub("Needs Plan Nada", status: "awaiting_plan", created: 2.hours.ago, answered: 90.minutes.ago)
    c = sub("Active Adam", status: "active", created: 3.hours.ago, answered: 170.minutes.ago)
    sub("Fourth Fady", status: "active", created: 4.hours.ago)

    rows = home["newClients"]
    assert_equal [ a.id, b.id, c.id ], rows.map { |r| r["subscriptionId"] }
    assert_equal %w[answering needs_plan active], rows.map { |r| r["status"] }
    assert_equal({ "subscriptionId" => b.id, "clientId" => b.client_id, "clientName" => "Needs Plan Nada",
                   "packageName" => "Monthly", "status" => "needs_plan",
                   "subscribedAt" => b.created_at.iso8601,
                   "answeredAt" => b.questionnaire_submitted_at.iso8601 }, rows[1])
    assert_nil rows[0]["answeredAt"]
  end

  test "best seller: paid subscriptions of the last 30 days grouped by package" do
    yearly = package("Yearly", 300_000)
    pay(sub("A", status: "active"), at: 1.day.ago)
    pay(sub("B", status: "active"), at: 2.days.ago)
    pay(sub("C", status: "active", pkg: yearly), at: 3.days.ago)
    pay(sub("Old", status: "active", pkg: yearly), at: 31.days.ago)
    pay(sub("Old2", status: "active", pkg: yearly), at: 40.days.ago)
    pay(sub("Failed", status: "active", pkg: yearly), status: "failed")
    pay(sub("Refunded", status: "active", pkg: yearly), at: 1.day.ago, status: "refunded")

    assert_equal({ "packageId" => @package.id, "name" => "Monthly", "pricePiastres" => 50_000, "sold" => 2,
                   "totalSold" => 3, "others" => [ { "name" => "Yearly", "sold" => 1 } ] }, home["bestSeller"])
  end

  test "best seller is null when nothing sold in the last 30 days" do
    pay(sub("Old", status: "active"), at: 31.days.ago)

    assert_nil home["bestSeller"]
  end

  test "ending soon: active subscriptions ending within 7 days, soonest first" do
    later = sub("Later Lina", status: "active", ends: 6.days.from_now)
    soon = sub("Soon Sami", status: "active", ends: 1.day.from_now)
    sub("Far Fadi", status: "active", ends: 8.days.from_now)
    sub("Ended Ed", status: "active", ends: 1.hour.ago)
    sub("Waiting Wael", status: "awaiting_plan", ends: 2.days.from_now)

    assert_equal [
      { "subscriptionId" => soon.id, "clientName" => "Soon Sami", "endsAt" => soon.ends_at.iso8601 },
      { "subscriptionId" => later.id, "clientName" => "Later Lina", "endsAt" => later.ends_at.iso8601 }
    ], home["endingSoon"]
  end

  test "another coach's clients, chats and sales never count" do
    other = Coach.create!(phone: "+201012348002", password_hash: "h", full_name: "Other", status: "approved")
    theirs = sub("Theirs Tom", status: "awaiting_plan", answered: 1.day.ago, pkg: package("P", 1000, coach: other),
                 coach: other)
    pay(theirs)
    client_message(theirs)

    result = home
    assert_equal 0, result["plansToWrite"]["count"]
    assert_equal 0, result["unreadChats"]["count"]
    assert_equal 0, result["activeClients"]
    assert_equal 0, result["dueToYouPiastres"]
    assert_equal [], result["newClients"]
    assert_nil result["bestSeller"]
  end
end
