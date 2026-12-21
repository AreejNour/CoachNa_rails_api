require "test_helper"
require "support/delete_account"

class ProviderApp::DeletionDateServiceTest < ActiveSupport::TestCase
  include DeleteAccount

  setup do
    freeze_time
    make_place(kind: "trainer")
  end

  def plan(user = @owner)
    account = account_of(user)
    assert_no_trips { ProviderApp::DeletionDateService.new(account).call }
  end

  test "nothing left: the account can go now" do
    session(coach: @owner)
    package(used: 8)
    assert_equal [ nil, 0, 0 ], plan.to_h.values_at(:date, :clients, :sessions)
  end

  test "a booked session holds it until the session ends" do
    slot = session(coach: @owner, at: 3.days.from_now).tap { book(_1) }
    assert_equal [ slot.ends_at, 1, 1 ], plan.to_h.values_at(:date, :clients, :sessions)
  end

  test "a seat being paid for holds it too" do
    slot = session(coach: @owner, at: 3.days.from_now).tap { book(_1, "pending_payment") }
    assert_equal slot.ends_at, plan.date
  end

  test "a package with sessions left holds it until its last day" do
    sub = package(used: 2, ends_at: 30.days.from_now)
    assert_equal [ sub.ends_at, 1, 0 ], plan.to_h.values_at(:date, :clients, :sessions)
    assert_equal [ sub.id ], plan.waiting.map(&:id)
  end

  test "the later of the two wins" do
    sub = package(used: 2, ends_at: 10.days.from_now)
    slot = session(coach: @owner, at: 20.days.from_now).tap { book(_1).update_columns(subscription_id: sub.id) }
    assert_equal slot.ends_at, plan.date
    assert_equal 1, plan.clients
  end

  test "a package all used, or past its last day, doesn't hold it" do
    package(used: 8)
    package(used: 2, ends_at: 1.day.ago)
    assert_nil plan.date
  end
end
