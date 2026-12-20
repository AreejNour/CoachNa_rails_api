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

  # ---- Cancelled

  def give_back_all
    context = ProviderApp::SessionChangeContext.load(provider_id: @academy.id, session_id: @slot.id, cancelling: true)
    change = ProviderApp::SessionChangeDto.new(context, provider: @academy, now: Time.current)
    assert_no_trips { ProviderApp::SubscriptionService.new(change).give_back_all }
  end

  test "cancelled: two places of one package give two sessions back, two on one payment one refund check" do
    with_child(buyer(used: 3))
    with_child(buyer(single: true))
    settled = give_back_all
    assert_equal [ { type: "package", left: 6, total: 8 }, { type: "package", left: 7, total: 8 }, { type: "refund", amount_piastres: 25_000 }, nil ].to_set, settled.people.map(&:outcome).to_set
    assert_equal [ 1, [ 1 ] ], [ settled.payments.size, settled.subscriptions.map(&:sessions_used) ]
  end

  test "cancelled: someone still paying isn't settled" do
    buyer(status: "pending_payment", paid: true)
    assert_equal [ [], [], [] ], give_back_all.then { [ _1.people, _1.subscriptions, _1.payments ] }
  end

  test "cancelled in a gym: it gives back too, and only one ended membership of a client becomes active" do
    @academy.update!(kind: "gym")
    first = buyer(used: 3)
    second = with_child(first)
    bought = Subscription.find(first.subscription_id)
    other = bought.dup.tap { _1.save! }
    second.update!(subscription_id: other.id)
    Subscription.where(id: [ bought.id, other.id ]).update_all(partner_type: "gym", status: "ended")
    assert_equal [ [ 2, "active" ], [ 2, "ended" ] ], give_back_all.then { |settled| [ bought, other ].map { |sub| settled.subscriptions.find { _1.id == sub.id }.then { [ _1.sessions_used, _1.status ] } } }
    bought.dup.tap { _1.assign_attributes(partner_type: "gym", status: "active") }.save!
    assert_equal %w[ended ended], give_back_all.subscriptions.map(&:status)
  end
end
