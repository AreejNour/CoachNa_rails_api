require "test_helper"

class Admin::PaymentRefundTest < ActiveSupport::TestCase
  setup do
    CoachApp::QueuePublisher.adapter = CoachApp::QueuePublisher::TestAdapter.new
    @admin = AdminUser.create!(email: "refunds@coachna.app", name: "Refunder", password: "Secret123")
    @coach = Coach.create!(full_name: "Coach Mona Ali", phone: "+201000000501", password_hash: "h", status: "approved")
    @client = Client.create!(phone: "+201000000502", password_hash: "h", full_name: "Nour Hassan",
                             email: "nour@example.com")
    @sub = Subscription.create!(client: @client, coach: @coach, status: "active", price_piastres: 25_000,
                                commission_percent: 10, commission_piastres: 2_500,
                                starts_at: Time.current, ends_at: 30.days.from_now)
    @payment = Payment.create!(client_id: @client.id, purpose: "subscription", subscription_id: @sub.id,
                               amount_piastres: 25_000, provider: "paymob", status: "paid",
                               provider_ref: "574588", paid_at: Time.current)
    @calls = []
  end

  teardown { CoachApp::QueuePublisher.adapter = nil }

  # Runs the block with Paymob's adapter answering `result` (or raising it), recording each call.
  def with_gateway(result = nil, &block)
    calls = @calls
    impl = lambda do |payment:, amount_piastres:|
      calls << { payment_id: payment.id, amount_piastres: amount_piastres }
      raise result if result.is_a?(Exception)

      result || { provider_ref: "RF-#{calls.size}", details: { "id" => calls.size, "success" => true,
                                                                "hmac" => "sig", "order" => { "hmac" => "n" } } }
    end
    swap_method(PaymentGateways::Paymob, :refund!, impl, &block)
  end

  def refund!(amount, reason: "Client asked", end_subscription: false, payment: @payment, expected_remaining: payment.reload.refundable_piastres)
    Admin::PaymentRefund.call!(payment: payment, admin: @admin, amount_piastres: amount,
                               reason: reason, end_subscription: end_subscription, expected_remaining: expected_remaining)
  end

  def emails = OutboxMessage.where(kind: "email").order(:created_at).to_a

  test "a successful refund clears the refund-needed flag" do
    @payment.update!(refund_needed_at: Time.current)
    with_gateway { refund!(25_000) }
    assert_nil @payment.reload.refund_needed_at
    assert_equal "refunded", @payment.status
  end

  test "who paid is not kept with the gateway's answer" do
    person = { "first_name" => "Nour", "phone_number" => "+201000000502" }
    details = { "id" => 9, "billing_data" => person, "public_customer_fingerprint" => "x",
                "order" => { "id" => 5, "shipping_data" => person }, "payment_key_claims" => { "billing_data" => person, "currency" => "EGP" } }
    with_gateway({ provider_ref: "RF-9", details: details }) { refund!(10_000) }
    assert_equal({ "id" => 9, "order" => { "id" => 5 }, "payment_key_claims" => { "currency" => "EGP" } }, ::PaymentRefund.last.provider_details)
  end

  test "a partial refund records a row, keeps the payment paid and calls the gateway once" do
    with_gateway do
      refund = refund!(10_000, reason: "  Client asked  ")

      assert_kind_of ::PaymentRefund, refund
      assert refund.persisted?
      assert_equal 10_000, refund.amount_piastres
      assert_equal "Client asked", refund.reason
      assert_equal @admin.id, refund.admin_user_id
      assert_equal "RF-1", refund.provider_ref
      assert_equal({ "id" => 1, "success" => true, "order" => {} }, refund.provider_details)
    end
    assert_equal [ { payment_id: @payment.id, amount_piastres: 10_000 } ], @calls
    @payment.reload
    assert_equal "paid", @payment.status
    assert_equal 10_000, @payment.refunded_piastres
    assert_equal 15_000, @payment.refundable_piastres
    assert_equal "active", @sub.reload.status
  end

  test "refunding the rest marks the payment refunded" do
    with_gateway do
      refund!(10_000)
      refund!(15_000)
    end
    assert_equal "refunded", @payment.reload.status
    assert_equal 25_000, @payment.refunded_piastres
    assert_equal 0, @payment.refundable_piastres
  end

  test "end_subscription cancels a running subscription" do
    with_gateway { refund!(25_000, end_subscription: true) }
    assert_equal "cancelled", @sub.reload.status
  end

  test "the subscription is untouched when the box is not ticked, even on a full refund" do
    with_gateway { refund!(25_000, end_subscription: false) }
    assert_equal "active", @sub.reload.status
  end

  test "end_subscription on an already ended subscription refunds and leaves it as it is" do
    %w[ended cancelled].each_with_index do |status, i|
      @sub.update_columns(status: status)
      with_gateway { refund!(1_000 * (i + 1), end_subscription: true) }
      assert_equal status, @sub.reload.status
    end
    assert_equal 2, @payment.refunds.count
    assert_equal "false", emails.last.payload["data"]["subscriptionEnded"]
  end

  test "enqueues the patient's refund email with the amount, coach and whether it ended" do
    with_gateway do
      refund!(10_050, end_subscription: false)
      refund!(14_950, end_subscription: true)
    end
    first, second = emails
    assert_equal({ "to" => "nour@example.com", "template" => "payment_refunded", "firstName" => "Nour",
                   "data" => { "amountEgp" => "100.50", "coachName" => "Coach Mona Ali",
                               "subscriptionEnded" => "false" } }, first.payload)
    assert_equal "149.50", second.payload["data"]["amountEgp"]
    assert_equal "true", second.payload["data"]["subscriptionEnded"]
  end

  test "a whole-pound amount is sent without decimals" do
    with_gateway { refund!(15_000) }
    assert_equal "150", emails.last.payload["data"]["amountEgp"]
  end

  test "no email when the patient has no email address" do
    @client.update_columns(email: nil)
    with_gateway { refund!(15_000) }
    assert_empty emails
    assert_equal 1, @payment.refunds.count
  end

  test "invalid amounts and reasons raise Invalid without calling the gateway" do
    with_gateway do
      [ [ 0, "x" ], [ -5, "x" ], [ 25_001, "x" ], [ nil, "x" ], [ 100, "" ], [ 100, "   " ], [ 100, "a" * 501 ] ].each do |amount, reason|
        assert_raises(Admin::PaymentRefund::Invalid, "amount=#{amount.inspect} reason=#{reason.length}") do
          refund!(amount, reason: reason)
        end
      end
      refund!(100, reason: "a" * 500)
    end
    assert_equal 1, @calls.size
  end

  test "more than what is left after earlier refunds is Invalid" do
    with_gateway do
      refund!(20_000)
      error = assert_raises(Admin::PaymentRefund::Invalid) { refund!(5_001) }
      assert_includes error.message, "EGP 50.00"
    end
    assert_equal 1, @calls.size
  end

  test "payments that are not refundable raise Invalid without calling the gateway" do
    with_gateway do
      { provider: "simulated" }.then { |a| @payment.update_columns(a); assert_raises(Admin::PaymentRefund::Invalid) { refund!(100) } }
      @payment.update_columns(provider: "paymob", status: "pending")
      assert_raises(Admin::PaymentRefund::Invalid) { refund!(100) }
      @payment.update_columns(status: "refunded")
      assert_raises(Admin::PaymentRefund::Invalid) { refund!(100) }
      @payment.update_columns(status: "paid", provider_ref: nil)
      assert_raises(Admin::PaymentRefund::Invalid) { refund!(100) }
    end
    assert_empty @calls
    assert_equal 0, ::PaymentRefund.count
  end

  test "only subscription payments can be refunded" do
    @payment.update_columns(purpose: "order", subscription_id: nil, order_id: SecureRandom.uuid)
    with_gateway { assert_raises(Admin::PaymentRefund::Invalid) { refund!(100) } }
    assert_empty @calls
  end

  test "no email for a subscription with no coach (a gym), which the email can't name" do
    @sub.update_columns(partner_type: "gym", coach_id: nil)
    with_gateway { refund!(100) }
    assert_empty emails
  end

  test "a training single-session payment's refund emails the client, naming the provider" do
    provider = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    sub = Subscription.create!(client: @client, coach: nil, partner_type: "training", provider_id: provider.id,
                               provider_package_id: nil, status: "active", price_piastres: 15_000, commission_percent: 10,
                               commission_piastres: 1_500, starts_at: Time.current, ends_at: 3.days.from_now)
    pay = Payment.create!(client_id: @client.id, purpose: "subscription", subscription_id: sub.id, amount_piastres: 15_000,
                          provider: "paymob", status: "paid", provider_ref: "774411", paid_at: Time.current,
                          refund_needed_at: Time.current)
    with_gateway { refund!(15_000, payment: pay) }
    assert_equal 1, emails.size
    payload = emails.first.payload
    assert_equal "nour@example.com", payload["to"]
    assert_equal "payment_refunded", payload["template"]
    assert_equal({ "amountEgp" => "150", "coachName" => "Swim Academy", "kind" => "session", "subscriptionEnded" => "false" },
                 payload["data"])
  end

  test "no email or notification for a gym subscription with a provider_id" do
    pay = provider_payment(type: "gym", package: nil)
    with_gateway { refund!(15_000, payment: pay, end_subscription: true) }
    assert_empty emails
    assert_empty pushes
  end

  def pushes = Notification.where(recipient_type: "client", recipient_id: @client.id, type: "refund").to_a

  def provider_payment(type: "training", package: SecureRandom.uuid, sessions: 0)
    provider = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    sub = Subscription.create!(client: @client, coach: nil, partner_type: type, provider_id: provider.id,
                               provider_package_id: package, status: "active", price_piastres: 15_000, commission_percent: 10,
                               commission_piastres: 1_500, starts_at: Time.current, ends_at: 30.days.from_now)
    branch = Branch.create!(provider: provider, name: "Main", status: "active")
    sessions.times do |i|
      at = (i + 1).days.from_now
      slot = SessionSlot.create!(provider: provider, branch: branch, kind: "group", starts_at: at, ends_at: at + 1.hour, capacity: 5, booked_count: 1)
      Booking.create!(client_id: @client.id, slot: slot, provider: provider, subscription_id: sub.id, party_size: 1, status: "booked")
    end
    Payment.create!(client_id: @client.id, purpose: "subscription", subscription_id: sub.id, amount_piastres: 15_000,
                    provider: "paymob", status: "paid", provider_ref: "880", paid_at: Time.current)
  end

  test "refunding and ending a training package tells the client how many sessions were cancelled" do
    pay = provider_payment(sessions: 3)
    with_gateway { refund!(15_000, payment: pay, end_subscription: true) }
    assert_equal({ "amountEgp" => "150", "coachName" => "Swim Academy", "kind" => "package", "subscriptionEnded" => "true",
                   "cancelledSessions" => "3" }, emails.last.payload["data"])
    push = pushes.sole
    assert_equal "أعدنا إليك ١٥٠ جنيه", push.title
    assert_equal "باقتك مع Swim Academy. انتهت باقتك. أُلغيت حصصك الـ٣ القادمة.", push.body
    assert_equal "We refunded EGP 150", push.title_en
    assert_equal "Your package with Swim Academy. Your package has ended. Your 3 upcoming sessions were cancelled.", push.body_en
    assert_equal({ "screen" => "training_bookings" }, push.data)
  end

  test "a partial package refund that keeps the package says only that money came back" do
    pay = provider_payment(sessions: 2)
    with_gateway { refund!(5_050, payment: pay) }
    assert_equal({ "amountEgp" => "50.50", "coachName" => "Swim Academy", "kind" => "package", "subscriptionEnded" => "false" },
                 emails.last.payload["data"])
    assert_equal [ "أعدنا إليك ٥٠٫٥٠ جنيه", "باقتك مع Swim Academy." ], [ pushes.sole.title, pushes.sole.body ]
    assert_equal 2, Booking.where(subscription_id: pay.subscription_id, status: "booked").count
  end

  test "the notification goes out even when the client has no email" do
    pay = provider_payment(sessions: 1)
    @client.update_columns(email: nil)
    with_gateway { refund!(15_000, payment: pay, end_subscription: true) }
    assert_empty emails
    assert_includes pushes.sole.body_en, "Your upcoming session was cancelled."
  end

  test "a stale in-memory payment is re-read under the lock before checking" do
    stale = Payment.find(@payment.id)
    with_gateway do
      refund!(25_000)
      assert_raises(Admin::PaymentRefund::Invalid) { refund!(1, payment: stale) }
    end
    assert_equal 1, @calls.size
  end

  test "a gateway refusal records nothing, changes nothing and carries the gateway message" do
    with_gateway(PaymentGateways::RefundError.new("Insufficient balance")) do
      error = assert_raises(PaymentGateways::RefundError) { refund!(25_000, end_subscription: true) }
      assert_equal "Insufficient balance", error.message
    end
    assert_equal 0, ::PaymentRefund.count
    assert_equal "paid", @payment.reload.status
    assert_equal "active", @sub.reload.status
    assert_empty emails
  end

  # ---- ending a training purchase: who is told that its sessions are gone

  def academy
    @academy ||= give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming").tap do |provider|
      @branch = Branch.create!(provider: provider, name: "Main", status: "active")
      @owner, @sara, @lina = [ [ "Omar", true ], [ "Sara", false ], [ "Lina", false ] ].each_with_index.map do |(name, owner), i|
        GymUser.create!(provider: provider, name: name, phone: "+20101237009#{i}", is_owner: owner, status: "active")
      end
    end
  end

  def training_payment(package:, coaches:)
    pkg = ProviderPackage.create!(provider: academy, name: "Pack", duration_days: 30, price_piastres: 15_000, session_count: 8, booking_type: "private") if package
    sub = Subscription.create!(client: @client, partner_type: "training", provider_id: academy.id, provider_package_id: pkg&.id, status: "active", price_piastres: 15_000,
                               commission_percent: 10, commission_piastres: 1_500, starts_at: Time.current, ends_at: 30.days.from_now, sessions_total: 8, sessions_used: 1)
    coaches.each_with_index do |coach, i|
      at = Time.utc(2030, 1, 7 + i, 16, 0)
      slot = SessionSlot.create!(provider: academy, branch: @branch, coach_id: coach&.id, kind: "private", starts_at: at, ends_at: at + 1.hour, capacity: 1, booked_count: 1)
      Booking.create!(client: @client, slot: slot, provider: academy, subscription_id: sub.id, party_size: 1, status: "booked")
    end
    Payment.create!(client_id: @client.id, purpose: "subscription", subscription_id: sub.id, amount_piastres: 15_000, provider: "paymob", status: "paid",
                    provider_ref: "774412", paid_at: Time.current)
  end

  def sent_to(type) = OutboxMessage.where(kind: "push").map(&:payload).select { _1.dig("recipient", "type") == type }
  # The staff are told through Notify (Node words it: src/notify/catalog/session-staff.ts, whose tests hold the old text).
  def staff_told = OutboxMessage.where(kind: "notify").map(&:payload).select { _1["type"] == "session.client_removed.staff" }

  test "ending a package tells each session's coach and the owner once" do
    travel_to Time.utc(2030, 1, 1, 10, 0)
    academy
    pay = training_payment(package: true, coaches: [ @sara, @sara, @lina, nil ])
    with_gateway { refund!(15_000, payment: pay, end_subscription: true) }
    assert_empty sent_to("provider")
    told = staff_told.to_h { [ _1.dig("to", "id"), _1 ] }
    assert_equal 3, staff_told.size
    assert_equal [ @owner.id, @sara.id, @lina.id ].sort, told.keys.sort
    slots = Booking.where(client_id: @client.id).joins(:slot).order("session_slots.starts_at").to_a
    first = ->(id) { told[id]["facts"].values_at("count", "startsAt", "slotIds") }
    assert_equal [ 4, "2030-01-07T16:00:00.000Z", slots.map(&:slot_id) ], first.(@owner.id)
    assert_equal [ 2, "2030-01-07T16:00:00.000Z", slots.first(2).map(&:slot_id) ], first.(@sara.id)
    assert_equal [ 1, "2030-01-09T16:00:00.000Z", [ slots[2].slot_id ] ], first.(@lina.id)
    assert_equal({ "bookingId" => slots.first.id }, told[@sara.id]["refs"])
    assert_equal %w[in_app push], told[@sara.id]["channels"]
  end

  test "a refunded single session tells its client in the app and by email that it was cancelled" do
    travel_to Time.utc(2030, 1, 1, 10, 0)
    academy
    pay = training_payment(package: false, coaches: [ @sara ])
    with_gateway { refund!(15_000, payment: pay, end_subscription: true) }
    push = sent_to("client").sole
    assert_equal [ "We refunded EGP 150", "Your session with Swim Academy. It was cancelled." ], [ push["title"]["en"], push["body"]["en"] ]
    assert_equal @client.id, push["recipient"]["id"]
    assert_equal [ "session", "true", "1" ], emails.last.payload["data"].values_at("kind", "subscriptionEnded", "cancelledSessions")
    assert_equal [ @owner.id, @sara.id ].sort, staff_told.map { _1.dig("to", "id") }.sort
  end

  test "a refund that cancels no session tells no coach" do
    academy
    pay = training_payment(package: false, coaches: [])
    with_gateway { refund!(15_000, payment: pay, end_subscription: true) }
    assert_empty sent_to("provider")
    assert_empty staff_told
    assert_equal "Your session with Swim Academy.", sent_to("client").sole["body"]["en"]
  end
end

# Commits for real so two threads hold separate connections and contend for the payment row lock.
class Admin::PaymentRefundConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    CoachApp::QueuePublisher.adapter = CoachApp::QueuePublisher::TestAdapter.new
    @admin = AdminUser.create!(email: "race@coachna.app", name: "Race", password: "Secret123")
    @coach = Coach.create!(full_name: "Race Coach", phone: "+201000000601", password_hash: "h", status: "approved")
    @client = Client.create!(phone: "+201000000602", password_hash: "h", full_name: "Race Client")
    @sub = Subscription.create!(client: @client, coach: @coach, status: "active", price_piastres: 25_000,
                                commission_percent: 10, commission_piastres: 2_500,
                                starts_at: Time.current, ends_at: 30.days.from_now)
    @payment = Payment.create!(client_id: @client.id, purpose: "subscription", subscription_id: @sub.id,
                               amount_piastres: 25_000, provider: "paymob", status: "paid", provider_ref: "RACE-1")
  end

  teardown do
    CoachApp::QueuePublisher.adapter = nil
    ::PaymentRefund.where(payment_id: @payment&.id).delete_all
    OutboxMessage.delete_all
    Payment.where(id: @payment&.id).delete_all
    Subscription.where(id: @sub&.id).delete_all
    Client.where(id: @client&.id).delete_all
    Coach.where(id: @coach&.id).delete_all
    AdminUser.where(id: @admin&.id).delete_all
  end

  test "two admins refunding at once can never refund more than was paid" do
    in_gateway = Queue.new
    release = Queue.new
    calls = Queue.new
    impl = lambda do |payment:, amount_piastres:|
      calls << amount_piastres
      in_gateway << true
      release.pop
      { provider_ref: "RF-#{SecureRandom.hex(3)}", details: { "success" => true } }
    end

    results = []
    swap_method(PaymentGateways::Paymob, :refund!, impl) do
      threads = 2.times.map do
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            Admin::PaymentRefund.call!(payment: Payment.find(@payment.id), admin: @admin, amount_piastres: 20_000,
                                       reason: "race", end_subscription: false, expected_remaining: 25_000)
            :ok
          rescue Admin::PaymentRefund::Invalid
            :invalid
          rescue StandardError => error
            in_gateway << error   # never leave the main thread waiting
            error
          end
        end
      end
      begin
        # The first one is inside the gateway call, holding the row lock.
        assert_equal true, in_gateway.pop(timeout: 10)
        sleep 0.3             # give the second one time to block on the lock (it must not reach the gateway)
        assert_equal 1, calls.size
      ensure
        2.times { release << true }
        results = threads.map { |t| t.join(10) ? t.value : :hung }
      end
    end

    assert_equal %i[invalid ok], results.sort
    assert_equal 1, calls.size
    assert_equal 20_000, ::PaymentRefund.where(payment_id: @payment.id).sum(:amount_piastres)
  end
end
