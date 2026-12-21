require "test_helper"
require "support/delete_account"

class ProviderApp::DeleteAccountDtoTest < ActiveSupport::TestCase
  include DeleteAccount

  setup do
    freeze_time
    make_place
  end

  def account(user = @owner)
    loaded = load_account(user)
    assert_no_trips { ProviderApp::DeleteAccountDto.new(loaded) }
  end

  test "everything by name, without a query" do
    rule = weekly
    free = session(rule)
    sub = package(used: 3)
    loaded = load_account(@owner)
    dto = assert_no_trips { ProviderApp::DeleteAccountDto.new(loaded) }
    assert dto.owner?
    assert_equal [ free.id ], dto.empty_sessions.map(&:id)
    assert_equal [ rule.id, @sara.id, true, sport_id("swimming") ], dto.weekly_times.sole.then { [ _1.id, _1.coach_id, _1.published, _1.sport_id ] }
    assert_equal sub.id, dto.packages.sole.id
    assert_equal Payment.find_by(subscription_id: sub.id).id, dto.packages.sole.payment_id
    assert dto.packages.sole.payment_version.present?
  end

  test "a session is taken when a client is booked or paying, or a seat is counted" do
    booked = session.tap { book(_1) }
    paying = session(at: 4.days.from_now).tap { book(_1, "pending_payment") }
    counted = session(at: 5.days.from_now, booked_count: 1)
    free = session(at: 6.days.from_now)
    dto = account
    assert_equal [ booked.id, paying.id, counted.id ], dto.taken_sessions.map(&:id)
    assert_equal [ free.id ], dto.empty_sessions.map(&:id)
  end

  test "at most 50 taken sessions are shown, the soonest first" do
    60.times { |i| session(at: (60 - i).days.from_now).tap { book(_1) } }
    dto = account
    assert_equal 60, dto.taken_sessions.size
    assert_equal 50, dto.shown_taken.size
    assert_equal dto.taken_sessions.map(&:starts_at).min, dto.shown_taken.first.starts_at
  end

  test "who is the owner, from an owner or from a coach" do
    assert_equal @owner.id, account(@owner).owner_id
    assert_equal @owner.id, account(@sara).owner_id
    assert_not account(@sara).owner?
  end

  test "the sports packages can be at an academy: what the coaches teach without the one leaving, never the academy's list" do
    ids = ->(*keys) { keys.map { sport_id(_1) }.sort }
    give_sports(@provider)
    give_sports(@owner, "football")
    give_sports(@sara, "swimming", "tennis")
    give_sports(@omar, "swimming")
    dto = account(@sara)
    assert_equal ids.("football", "swimming", "tennis"), dto.package_sports.sort
    assert_equal ids.("football", "swimming"), dto.package_sports(leaving: @sara.id).sort
    give_sports(@provider, "padel")
    assert_equal ids.("football", "swimming"), account(@sara).package_sports(leaving: @sara.id).sort
  end

  test "an account already deleted or removed" do
    assert_not account.deleted?
    @owner.update!(deleted_at: Time.current)
    assert account.deleted?
  end
end
