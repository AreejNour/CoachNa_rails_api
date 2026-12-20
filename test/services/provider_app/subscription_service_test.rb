require "test_helper"
require "support/give_session"

# What people get back when their session moves to a time they can't come to: several places bought together.
class ProviderApp::SubscriptionServiceTest < ActiveSupport::TestCase
  include GiveSession

  setup do
    freeze_time
    make_given
    @later = 5.days.from_now
  end

  # The same purchase also has a place for the client's child.
  def with_child(place)
    kid = ClientChild.create!(client_id: place.client_id, first_name: "Ali", date_of_birth: "2017-01-01", gender: "male")
    SessionSlot.where(id: @slot.id).update_all("booked_count = booked_count + 1")
    Booking.create!(client: place.client, child: kid, slot: @slot, provider: @academy, subscription_id: place.subscription_id, status: "booked", created_at: 1.minute.from_now)
  end

  def settle
    context = ProviderApp::SessionChangeContext.load(provider_id: @academy.id, session_id: @slot.id, starts_at: @later)
    change = ProviderApp::SessionChangeDto.new(context, provider: @academy, now: Time.current)
    assert_no_trips { ProviderApp::SubscriptionService.new(change).follow_move(ProviderApp::SessionService.who_comes(change)) }
  end

  test "two places paid by one payment: one refund check" do
    place = buyer(single: true)
    [ place, with_child(place) ].each { busy_at(_1, @later) }
    settled = settle
    assert_equal 1, settled.payments.size
    assert_equal [ { type: "refund", amount_piastres: 25_000 }, nil ], settled.people.map(&:outcome)
  end

  test "two places of one package: two sessions go back" do
    with_child(buyer(ends_at: 4.days.from_now, used: 3))
    settled = settle
    assert_equal [ 6, 7 ], settled.people.map { _1.outcome[:left] }
    assert_equal [ [ 1, 7.days.from_now ] ], settled.subscriptions.map { [ _1.sessions_used, _1.ends_at ] }
  end

  test "a payment that was partly given back isn't flagged" do
    place = buyer(single: true)
    busy_at(place, @later)
    admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    PaymentRefund.create!(payment: Payment.find_by(subscription_id: place.subscription_id), amount_piastres: 1, reason: "x", admin_user_id: admin.id)
    assert_equal [ [], [ nil ] ], settle.then { [ _1.payments, _1.people.map(&:outcome) ] }
  end
end
