require "test_helper"
require "support/give_session"

class ProviderApp::CancelSessionOrchestratorTest < ActiveSupport::TestCase
  include GiveSession

  Writer = ProviderApp::SessionChangeWriter

  setup do
    freeze_time
    make_given
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
  end

  def four_kinds
    buyer
    buyer(single: true)
    with_child(buyer)
    buyer(status: "pending_payment")
  end

  test "as many trips for a hundred clients as for four, 16 at most with login" do
    four_kinds
    four = trips { assert_equal 3, cancel.notified }.size
    Booking.where(slot_id: @slot.id).delete_all
    @slot.reload.update!(status: "open", booked_count: 0)
    25.times { four_kinds }
    assert_equal four, trips { assert_equal 75, cancel.notified }.size
    assert_operator four + 2, :<=, 16
    puts "cancel a session: #{four + 2} trips" if ENV["SHOW"]
  end

  test "its values, and its bookings stay as they are" do
    package, paying = buyer(used: 3), buyer(status: "pending_payment")
    Booking.where(slot_id: @slot.id).update_all(coming: "yes")
    before = Booking.where(slot_id: @slot.id).order(:id).map(&:attributes)
    result = cancel(reason: " ill ")
    assert_equal [ "cancelled", Time.current, "ill", @owner.id, false, true, 2 ],
                 @slot.reload.then { [ _1.status, _1.cancelled_at, _1.cancel_reason, _1.cancelled_by, _1.cancelled_by_admin, _1.cancelled_coach_leaving, _1.booked_count ] }
    assert_equal before, Booking.where(slot_id: @slot.id).order(:id).map(&:attributes)
    assert_equal [ 1, 2 ], [ result.notified, Subscription.find(package.subscription_id).sessions_used ]
    assert_empty Notification.where(recipient_id: paying.client_id)
  end

  test "who hears, and a parent with a child once, with what is left in the end" do
    place = buyer(used: 3)
    with_child(place)
    place.client.update!(email: "nour@example.com")
    cancel(by: @admin)
    assert_equal %w[push whatsapp email push push], OutboxMessage.order(:created_at).pluck(:kind)
    note = Notification.find_by!(recipient_type: "client")
    assert_includes note.body_en, "The session is back in your package: 7 of 8 left."
    assert_equal({ "screen" => "training_bookings" }, note.data)
    assert_equal [ @owner.id, @sara.id ], Notification.where(recipient_type: "provider").pluck(:recipient_id).sort_by { _1 == @owner.id ? 0 : 1 }
  end

  test "the owner's own cancel: its coach hears, not the owner; a gym's people get no WhatsApp and keep no list" do
    @slot.update!(coach_id: nil)
    cancel(leaving: false)
    assert_equal 0, OutboxMessage.count
    @slot.reload.update!(status: "open", coach_id: @sara.id)
    @academy.update!(kind: "gym")
    seat
    cancel(leaving: false)
    assert_equal %w[push push], OutboxMessage.order(:created_at).pluck(:kind)
    assert_equal [ "client" ], Notification.pluck(:recipient_type)
  end

  # Runs `meanwhile` between the read and the write, in a transaction of its own, the first time. Returns how many times it wrote.
  def interrupted(meanwhile)
    real, count = Writer.method(:save!), 0
    swap_method(Writer, :save!, ->(rows) { (count += 1) == 1 && ActiveRecord::Base.transaction(requires_new: true) { meanwhile.call }; real.call(rows) }) { yield }
    count
  end

  test "a payment lands meanwhile: that client is told and gets their session back" do
    paying = buyer(used: 3, status: "pending_payment")
    result = nil
    assert_equal 2, interrupted(-> { paying.update!(status: "booked") }) { result = cancel }
    assert_equal [ 1, 2, 1 ], [ result.notified, Subscription.find(paying.subscription_id).sessions_used, Notification.where(recipient_id: paying.client_id).count ]
  end

  test "a client books an empty session meanwhile: a new time is required, and they keep it" do
    interrupted(-> { seat }) { assert_refused(422, "new time required") { cancel(leaving: false) } }
    assert_equal [ "open", 0 ], [ @slot.reload.status, OutboxMessage.count ]
  end

  test "a package is used meanwhile: read again" do
    bought = Subscription.find(buyer(used: 3).subscription_id)
    assert_equal 2, interrupted(-> { bought.update!(sessions_used: 5) }) { cancel }
    assert_equal 4, bought.reload.sessions_used
  end

  test "a payment is partly refunded meanwhile: not flagged" do
    paid = Payment.find_by(subscription_id: buyer(single: true).subscription_id)
    assert_equal 2, interrupted(-> { PaymentRefund.create!(payment: paid, amount_piastres: 1, reason: "x", admin_user_id: @admin.id) }) { cancel }
    assert_nil paid.reload.refund_needed_at
  end

  test "a gym client buys a new membership meanwhile: the ended one gets its session back and stays over" do
    @academy.update!(kind: "gym")
    ended = Subscription.find(buyer(used: 3).subscription_id)
    ended.update!(partner_type: "gym", status: "ended")
    renew = -> { ended.dup.tap { _1.status = "active" }.save! }
    assert_equal 2, interrupted(renew) { cancel(leaving: false) }
    assert_equal [ 2, "ended" ], ended.reload.then { [ _1.sessions_used, _1.status ] }
  end

  test "open requests to move it end as declined by staff" do
    request = ask_new_time(seat, created_at: 1.hour.ago, status: "pending")
    request.update!(cancel_kind: "move")
    cancel
    assert_equal [ "declined", "staff", @owner.id ], request.reload.then { [ _1.status, _1.decided_by_type, _1.decided_by_id ] }
  end
end
