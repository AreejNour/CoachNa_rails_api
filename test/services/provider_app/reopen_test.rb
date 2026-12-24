require "test_helper"
require "support/weekly_times"

# C Task 4 (plan 2026-12-23-c-open-times.md): when the last booking leaves a session of an open weekly time, the same statement
# makes it undecided again (kind, audience, decided_at NULL, capacity 0). Two bookings: it stays decided; a fixed time: never.
# Rails' release paths: the admin ending a subscription, a coach accepting a move elsewhere, a session moving without its people.
class ProviderApp::ReopenTest < ActiveSupport::TestCase
  include WeeklyTimes

  setup do
    skip "migration 0134 not applied" unless ProviderApp::OpenTimes.ready?
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
  end

  def open_time = weekly(kind: "group", kinds: %w[private group], audiences: %w[mixed women men], at_once: 2, group_size: 6, capacity: 6)
  def fixed_time = weekly(kind: "group", capacity: 6)

  # A decided session of `rule` with `people` bookings of the shared package.
  def decided(rule, people: 1, kind: "group", audience: "women")
    slot = session(rule, kind: kind, audience: audience, capacity: kind == "group" ? 6 : 1, decided_at: Time.current, place: 1)
    Array.new(people) { book(slot) }.then { [ SessionSlot.find(slot.id), _1 ] }
  end

  def undecided?(slot) = slot.reload.then { [ _1.kind, _1.audience, _1.decided_at, _1.capacity ] } == [ nil, nil, nil, 0 ]
  def end_subscription = Admin::SubscriptionCancellation.cancel!(Subscription.find(@sub.id))

  test "the admin ends the only client's package: the open time's session opens again" do
    slot, = decided(open_time)
    end_subscription
    assert_equal 0, slot.reload.booked_count
    assert undecided?(slot)
  end

  test "two bookings, one leaves: it stays decided" do
    slot, = decided(open_time)
    other = Client.create!(phone: phone, password_hash: HASH, full_name: "Other")
    other_sub = Subscription.create!(client: other, partner_type: "training", provider_id: @provider.id, status: "active", price_piastres: 1,
                                     commission_percent: 0, commission_piastres: 0, starts_at: 1.day.ago, ends_at: 90.days.from_now)
    SessionSlot.where(id: slot.id).update_all("booked_count = booked_count + 1")
    Booking.create!(client: other, slot: slot, subscription_id: other_sub.id, provider_id: @provider.id, status: "booked")
    end_subscription
    assert_equal [ 1, "group", "women", 6 ], slot.reload.then { [ _1.booked_count, _1.kind, _1.audience, _1.capacity ] }
  end

  test "a fixed time's session never opens again" do
    slot, = decided(fixed_time, audience: "mixed")
    end_subscription
    assert_equal [ 0, "group", "mixed", 6 ], slot.reload.then { [ _1.booked_count, _1.kind, _1.audience, _1.capacity ] }
    assert slot.decided_at
  end

  test "a cancelled session keeps what it was" do
    slot, = decided(open_time)
    slot.update_columns(status: "cancelled")
    SessionSlot.where(id: slot.id).update_all(ProviderApp::Reopen.set_sql("session_slots", "0").delete_prefix(", ").prepend("booked_count = 0, "))
    assert_equal [ "group", "women" ], slot.reload.then { [ _1.kind, _1.audience ] }
  end

  test "a session that moves without its only client opens again at its new time" do
    slot, (booking,) = decided(open_time)
    later = 5.days.from_now
    # The client is busy at the new time, so they don't come along.
    busy = session(nil, at: later, kind: "private", capacity: 1, coach: @omar)
    book(busy)
    change = ProviderApp::MoveSessionInputValidator.call!(session_id: slot.id, starts_at: later.utc.iso8601)
    ProviderApp::MoveSessionOrchestrator.call(provider: Provider.find(@provider.id), by: @owner, input: change)
    assert_equal "cancelled", booking.reload.status
    assert_equal [ 0, later.to_i ], slot.reload.then { [ _1.booked_count, _1.starts_at.to_i ] }
    assert undecided?(slot)
  end
  test "a coach accepts the only client's move elsewhere: the session left behind opens again" do
    slot, (booking,) = decided(open_time, kind: "private", audience: "women")
    at = 5.days.from_now.change(usec: 0)
    request = SessionReplacementRequest.create!(booking_id: booking.id, provider_id: @provider.id, client_id: @client.id, requested_by_type: "client",
                                                requested_by_id: @client.id, starts_at: at, ends_at: at + 1.hour, status: "pending", early: true, cancel_kind: "move")
    ProviderApp::AcceptReplacementOrchestrator.call(provider: Provider.find(@provider.id), gym_user: @owner, id: request.id)
    assert_equal "accepted", request.reload.status
    assert_equal 0, slot.reload.booked_count
    assert undecided?(slot)
  end

end
