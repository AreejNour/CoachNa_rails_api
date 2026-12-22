require "test_helper"
require "support/give_session"

# What a cancelled session returns: package sessions come back, single-session payments get flagged.
class ProviderApp::CancelSettlementTest < ActiveSupport::TestCase
  include ChangesSessions

  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @provider = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @branch = Branch.create!(provider: @provider, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @provider, name: "Owner", phone: "+201012370099", password_hash: HASH, is_owner: true, status: "active")
    coach = GymUser.create!(provider: @provider, name: "Sara", phone: "+201012370001", password_hash: HASH, status: "active")
    @slot = SessionSlot.create!(provider: @provider, branch: @branch, coach_id: coach.id, kind: "private", starts_at: 3.days.from_now,
                                ends_at: 3.days.from_now + 1.hour, capacity: 3)
    @seq = 0
    @admin = AdminUser.create!(email: "admin@coachna.app", name: "Admin", password: "Secret123")
  end

  def client(email: nil)
    @seq += 1
    Client.create!(phone: format("+2010777%05d", @seq), password_hash: HASH, full_name: "Client #{@seq}", email: email || "c#{@seq}@example.com")
  end

  def package_sub(client, used: 2, total: 8, ends_at: 30.days.from_now, status: "active")
    Subscription.create!(client: client, coach: nil, partner_type: "training", provider_id: @provider.id,
                         provider_package_id: SecureRandom.uuid, status: status, price_piastres: 80_000, commission_percent: 10,
                         commission_piastres: 8_000, starts_at: 10.days.ago, ends_at: ends_at, sessions_total: total, sessions_used: used)
  end

  def single_sub(client)
    Subscription.create!(client: client, coach: nil, partner_type: "training", provider_id: @provider.id, provider_package_id: nil,
                         status: "active", price_piastres: 25_000, commission_percent: 10, commission_piastres: 2_500,
                         starts_at: Time.current, ends_at: 3.days.from_now)
  end

  def pay(sub, status: "paid", amount: 25_000, **attrs)
    Payment.create!(client_id: sub.client_id, purpose: "subscription", subscription_id: sub.id, amount_piastres: amount,
                    provider: "paymob", status: status, paid_at: Time.current, **attrs)
  end

  def book(client, sub, status: "booked")
    Booking.create!(client: client, slot: @slot, provider: @provider, subscription_id: sub.id, party_size: 1, status: status)
  end

  # With clients booked, only the sessions of a coach who is leaving are cancelled without a new time.
  def cancel(by: @admin, reason: "Sick coach")
    cancel_session(@provider, @slot, by: by, reason: reason, leaving: true)
  end

  def push_body_en(client) = Notification.where(recipient_id: client.id, type: "session_cancelled").last.body_en
  def push_body_ar(client) = Notification.where(recipient_id: client.id, type: "session_cancelled").last.body
  def email_data = OutboxMessage.where(kind: "email").last.payload["data"]

  test "package booking: one session returns and the notice says how many are left" do
    c = client
    sub = package_sub(c, used: 2, total: 8)
    book(c, sub)
    cancel
    assert_equal 1, sub.reload.sessions_used
    assert_includes push_body_en(c), "The session is back in your package: 7 of 8 left."
    assert_includes push_body_ar(c), "عادت الحصة إلى باقتك: متبقٍ ٧ من ٨."
    assert_equal({ "type" => "package", "left" => 7, "total" => 8 }, email_data["outcome"])
  end

  test "package ending in 3 days gets seven days from now; an ended one comes back to active" do
    soon = client
    near = package_sub(soon, ends_at: 3.days.from_now)
    book(soon, near)
    gone = client
    ended = package_sub(gone, ends_at: 1.day.ago, status: "ended")
    book(gone, ended)
    far = client
    long = package_sub(far, ends_at: 40.days.from_now)
    original_end = long.ends_at
    book(far, long)

    freeze = Time.current
    cancel
    assert_in_delta (freeze + 7.days).to_f, near.reload.ends_at.to_f, 5
    assert_in_delta (freeze + 7.days).to_f, ended.reload.ends_at.to_f, 5
    assert_equal "active", ended.status
    assert_in_delta original_end.to_f, long.reload.ends_at.to_f, 1
  end

  test "sessions_used 0 stays 0" do
    c = client
    sub = package_sub(c, used: 0, total: 8)
    book(c, sub)
    cancel
    assert_equal 0, sub.reload.sessions_used
    assert_includes push_body_en(c), "8 of 8 left."
  end

  test "single paid session is flagged for refund and the notice says the amount" do
    c = client
    sub = single_sub(c)
    payment = pay(sub)
    book(c, sub)
    cancel
    assert_not_nil payment.reload.refund_needed_at
    assert_equal "paid", payment.status
    assert_includes push_body_en(c), "We'll refund EGP 250 to your card and email you when it's done."
    assert_includes push_body_ar(c), "سنرد ٢٥٠ جنيه إلى بطاقتك ونرسل لك رسالة عند الانتهاء."
    assert_equal({ "type" => "refund", "amountPiastres" => 25_000 }, email_data["outcome"])
  end

  test "a single session's client is told they can choose another session instead, and the notice opens that booking" do
    c = client
    sub = single_sub(c)
    pay(sub)
    booking = book(c, sub)
    cancel
    note = Notification.where(recipient_id: c.id, type: "session_cancelled").last
    assert_includes note.body_en, "We'll refund EGP 250 to your card and email you when it's done. You can also choose another session in the app instead of the refund."
    assert_includes note.body, "يمكنك أيضًا اختيار حصة أخرى من التطبيق بدلًا من استرداد المبلغ."
    assert_equal booking.id, note.data["bookingId"]
  end

  test "not at an academy CoachNa closed: nothing to choose there" do
    c = client
    sub = single_sub(c)
    pay(sub)
    book(c, sub)
    @provider.update!(status: "deactivated")
    cancel_session(@provider, @slot, by: @admin, reason: "Closed")
    note = Notification.where(recipient_id: c.id, type: "session_cancelled").last
    refute_includes note.body_en, "choose another session"
    assert_nil note.data["bookingId"]
  end

  test "a payment with a fractional amount shows two decimals" do
    c = client
    sub = single_sub(c)
    pay(sub, amount: 12_550)
    book(c, sub)
    cancel
    assert_includes push_body_en(c), "EGP 125.50 to your card"
    assert_includes push_body_ar(c), "سنرد ١٢٥٫٥٠ جنيه إلى بطاقتك"
  end

  test "already refunded, not paid, or already flagged payments are not flagged and carry no outcome" do
    refunded = client
    s1 = single_sub(refunded)
    p1 = pay(s1, status: "refunded")
    book(refunded, s1)
    pending = client
    s2 = single_sub(pending)
    p2 = pay(s2, status: "pending")
    book(pending, s2)
    flagged = client
    s3 = single_sub(flagged)
    at = 2.days.ago.change(usec: 0)
    p3 = pay(s3, refund_needed_at: at)
    book(flagged, s3)

    cancel
    assert_nil p1.reload.refund_needed_at
    assert_nil p2.reload.refund_needed_at
    assert_equal at, p3.reload.refund_needed_at
    [ refunded, pending, flagged ].each { assert_not_includes push_body_en(_1), "refund" }
    assert OutboxMessage.where(kind: "email").all? { _1.payload["data"]["outcome"].nil? }
  end

  test "a second cancel changes nothing" do
    c = client
    sub = package_sub(c, used: 2)
    book(c, sub)
    cancel
    assert_raises(ApiError) { cancel }
    assert_equal 1, sub.reload.sessions_used
  end

  test "a pending_payment hold is neither credited nor flagged" do
    c = client
    sub = single_sub(c)
    payment = pay(sub, status: "pending")
    book(c, sub, status: "pending_payment")
    pc = client
    psub = package_sub(pc, used: 3)
    book(pc, psub, status: "pending_payment")
    cancel
    assert_nil payment.reload.refund_needed_at
    assert_equal 3, psub.reload.sessions_used
  end

  test "an admin cancel does the same" do
    admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    c = client
    sub = package_sub(c, used: 1, total: 4)
    book(c, sub)
    cancel(by: admin)
    assert_equal 0, sub.reload.sessions_used
    assert_includes push_body_en(c), "4 of 4 left."
  end

  test "a booking whose subscription is unknown settles to nothing" do
    c = client
    Booking.create!(client: c, slot: @slot, provider: @provider, subscription_id: SecureRandom.uuid, party_size: 1, status: "booked")
    assert_nil ProviderApp::CancelSettlement.settle(Booking.last, Time.current)
    assert_equal 1, cancel.notified
  end
end
