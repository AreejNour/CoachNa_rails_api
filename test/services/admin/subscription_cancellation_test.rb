require "test_helper"

class Admin::SubscriptionCancellationTest < ActiveSupport::TestCase
  setup do
    @client = Client.create!(full_name: "Mona", phone: "+201000000801", password_hash: "h")
    @provider = Provider.create!(name: "Padel House", kind: "trainer", status: "approved")
    @branch = Branch.create!(provider: @provider, name: "Main", status: "active")
  end

  def subscription(status: "active", partner_type: "training")
    Subscription.create!(client: @client, coach: nil, partner_type: partner_type, provider_id: @provider.id, status: status,
                         price_piastres: 20_000, commission_percent: 10, commission_piastres: 2_000,
                         starts_at: 5.days.ago, ends_at: 20.days.from_now)
  end

  def booking(sub, at:, booking_status: "booked", slot_status: "open")
    slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @provider, branch: @branch, kind: "group", starts_at: at, ends_at: at + 1.hour,
                               capacity: 6, booked_count: 3, status: slot_status)
    Booking.create!(client_id: @client.id, slot: slot, provider: @provider, subscription_id: sub.id, party_size: 1, status: booking_status)
  end

  test "ending a training package frees its upcoming seats and keeps what already happened" do
    sub = subscription
    past = booking(sub, at: 2.days.ago)
    soon = booking(sub, at: 2.days.from_now)
    held = booking(sub, at: 3.days.from_now, booking_status: "pending_payment")
    called_off = booking(sub, at: 4.days.from_now, slot_status: "cancelled")
    other = booking(subscription, at: 2.days.from_now)

    assert Admin::SubscriptionCancellation.cancel!(sub)

    assert_equal "cancelled", sub.reload.status
    soon.reload
    assert_equal [ "cancelled", "staff", 2 ], [ soon.status, soon.cancelled_by, soon.slot.booked_count ]
    assert soon.cancelled_at
    assert_equal [ "pending_payment", 3 ], [ held.reload.status, held.slot.booked_count ]
    [ past, called_off, other ].each { |b| assert_equal [ "booked", 3 ], [ b.reload.status, b.slot.booked_count ] }
  end

  test "a package that ran out still frees what was booked after its end" do
    sub = subscription(status: "ended")
    past = booking(sub, at: 2.days.ago)
    b = booking(sub, at: 2.days.from_now)
    assert Admin::SubscriptionCancellation.endable?(sub)
    assert_equal 1, Admin::SubscriptionCancellation.cancel!(sub)
    assert_equal [ "cancelled", "staff", 2 ], [ b.reload.status, b.cancelled_by, b.slot.booked_count ]
    assert_equal [ "booked", "cancelled" ], [ past.reload.status, sub.reload.status ]
  end

  test "one that ended with nothing ahead, or was never paid, is left as it is" do
    ended = subscription(status: "ended")
    booking(ended, at: 2.days.ago)
    failed = subscription(status: "payment_failed")
    booking(failed, at: 2.days.from_now)
    [ ended, failed ].each do |sub|
      refute Admin::SubscriptionCancellation.endable?(sub)
      refute Admin::SubscriptionCancellation.cancel!(sub)
    end
    assert_equal %w[ended payment_failed], [ ended.reload.status, failed.reload.status ]
  end

  test "ending it twice frees the seats once" do
    sub = subscription
    b = booking(sub, at: 2.days.from_now)
    assert Admin::SubscriptionCancellation.cancel!(sub)
    refute Admin::SubscriptionCancellation.cancel!(sub)
    assert_equal 2, b.reload.slot.booked_count
  end
end
