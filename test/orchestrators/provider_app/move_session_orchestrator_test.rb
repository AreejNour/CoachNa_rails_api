require "test_helper"
require "support/give_session"

class ProviderApp::MoveSessionOrchestratorTest < ActiveSupport::TestCase
  include GiveSession

  Writer = ProviderApp::SessionChangeWriter

  setup do
    freeze_time
    make_given
    @later = 5.days.from_now
  end

  # One who comes along and one who can't, with a package and with this session alone.
  def four_kinds
    package, _, single = buyer, buyer(ends_at: 4.days.from_now), buyer(single: true)
    busy_at(buyer(single: true), @later)
    [ package, single ]
  end

  test "as many trips for a hundred clients as for four, 20 at most with login" do
    four_kinds
    session(coach: @sara, at: @later) # an empty time to cancel
    four = trips { move(at: @later) }.size
    Booking.where(slot_id: @slot.id).delete_all
    @slot.reload.update!(starts_at: 3.days.from_now, ends_at: 3.days.from_now + 1.hour, booked_count: 0)
    25.times { four_kinds }
    session(coach: @sara, at: @later)
    assert_equal four, trips { assert_equal 100, move(at: @later).notified }.size
    assert_operator four + 2, :<=, 20
    puts "move a session: #{four + 2} trips" if ENV["SHOW"]
  end

  test "who comes, who leaves and what they get back" do
    came, ended, single, busy = buyer, buyer(ends_at: 4.days.from_now), buyer(single: true), buyer(single: true)
    paying = buyer(ends_at: 4.days.from_now, status: "pending_payment")
    busy_at(busy, @later)
    Booking.where(slot_id: @slot.id).update_all(coming: "yes")
    result = move(at: @later)

    assert_equal [ came.id, single.id ].sort, result.people.select(&:moved?).map { _1.booking.id }.sort
    assert_equal({ ended.id => "package_ends", busy.id => "busy", paying.id => "package_ends" }, result.people.reject(&:moved?).to_h { [ _1.booking.id, _1.why ] })
    assert_equal 2, @slot.reload.booked_count
    assert_equal [ "booked", nil ], came.reload.then { [ _1.status, _1.coming ] }
    assert_equal [ "cancelled", "staff", "Main" ], ended.reload.then { [ _1.status, _1.cancelled_by, _1.left_session["branchName"] ] }
    assert_equal [ "cancelled", nil, nil ], paying.reload.then { [ _1.status, _1.cancelled_by, _1.left_session ] }
    assert_equal [ 1, 7.days.from_now ], Subscription.find(ended.subscription_id).then { [ _1.sessions_used, _1.ends_at ] }
    assert_equal @later + 1.hour, Subscription.find(single.subscription_id).ends_at
    assert_equal [ Time.current, nil ], [ busy, single ].map { Payment.find_by(subscription_id: _1.subscription_id).refund_needed_at }
  end

  test "its weekly time's own session at the new start gives up its place, whichever id comes first" do
    rule = AvailabilityRule.create!(sport_id: sport_id("football"), provider: @academy, branch: @branch, kind: "group", weekday: 1, start_time: "10:00", end_time: "11:00", capacity: 5, published: true, audience: "mixed")
    ids = [ "00000000-0000-4000-8000-000000000001", "ffffffff-ffff-4fff-bfff-ffffffffffff" ]
    [ ids, ids.reverse ].each do |given, mate|
      was = 3.days.from_now
      given = session(id: given, coach: @sara, at: was, rule: rule, kind: "group", sport_id: sport_id("football"))
      mate = session(id: mate, coach: @omar, at: @later, rule: rule)
      move(slot: given, at: @later)
      assert_equal [ rule.id, was, @later ], given.reload.then { [ _1.rule_id, _1.rule_starts_at, _1.starts_at ] }
      assert_equal [ nil, "open" ], mate.reload.then { [ _1.rule_id, _1.status ] }
      [ given, mate ].each(&:delete)
    end
  end

  test "the hourly job adds its weekly time's session at the new start meanwhile: that one gives up its place" do
    rule = AvailabilityRule.create!(sport_id: sport_id("football"), provider: @academy, branch: @branch, kind: "group", weekday: 1, start_time: "10:00", end_time: "11:00", capacity: 5, published: true, audience: "mixed")
    @slot.update!(rule: rule)
    late = nil
    assert_equal 2, interrupted(-> { late = session(coach: @omar, at: @later, rule: rule) }) { move(at: @later) }
    assert_equal [ rule.id, @later, nil ], [ @slot.reload.rule_id, @slot.starts_at, late.reload.rule_id ]
  end

  # Runs `meanwhile` between the read and the write, the first `times` times. Returns how many times it wrote.
  def interrupted(meanwhile, times: 1)
    real, count = Writer.method(:save!), 0
    swap_method(Writer, :save!, ->(rows) { (count += 1) <= times && ActiveRecord::Base.transaction(requires_new: true) { meanwhile.call }; real.call(rows) }) { yield }
    count
  end

  test "whatever changes meanwhile is read again: a booking, a payment that lands, a package used, a refund" do
    paying = buyer(ends_at: 4.days.from_now, status: "pending_payment")
    package = buyer(ends_at: 4.days.from_now)
    busy = buyer(single: true)
    busy_at(busy, @later)
    admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    { -> { seat } => nil,
      -> { paying.update!(status: "booked") } => -> { assert_equal [ "staff", 1 ], [ paying.reload.cancelled_by, Subscription.find(paying.subscription_id).sessions_used ] },
      -> { Subscription.find(package.subscription_id).update!(sessions_used: 5) } => -> { assert_equal 4, Subscription.find(package.subscription_id).sessions_used },
      -> { PaymentRefund.create!(payment: Payment.find_by(subscription_id: busy.subscription_id), amount_piastres: 1, reason: "x", admin_user_id: admin.id) } =>
        -> { assert_nil Payment.find_by(subscription_id: busy.subscription_id).refund_needed_at } }.each do |meanwhile, then_check|
      ActiveRecord::Base.transaction(requires_new: true, joinable: false) do
        assert_equal 2, interrupted(meanwhile) { move(at: @later) }
        then_check&.call
        raise ActiveRecord::Rollback
      end
    end
  end

  test "handed over meanwhile: the owner looks again" do
    interrupted(-> { @slot.update!(coach: @omar) }) { assert_refused(409, "session not open") { move(at: @later) } }
    assert_equal 0, OutboxMessage.count
  end

  test "three tries at most, and nothing is left behind" do
    buyer(ends_at: 4.days.from_now)
    tries = interrupted(-> { SessionSlot.where(id: @slot.id).update_all("booked_count = booked_count + 1") }, times: 9) { assert_refused(409, "session not open") { move(at: @later) } }
    assert_equal [ 3, 0, 0, 1 ], [ tries, OutboxMessage.count, Notification.count, Booking.where(slot_id: @slot.id, status: "booked").count ]
  end

  test "asking first and moving refuse the same, and asking saves nothing" do
    four_kinds
    ask = ->(**to) { ProviderApp::CheckMoveOrchestrator.call(provider: @academy, input: ProviderApp::MoveSessionInputValidator.call!(session_id: @slot.id, **to)) }
    assert_equal 3, trips { assert_equal({ moving: 2, packageEnds: 1, busy: 1, refunds: 1 }, ask.call(starts_at: @later.iso8601)) }.size
    session(coach: @sara, at: @later, kind: "group")
    [ [ 409, "coach busy", {} ], [ 400, "invalid time", { starts_at: 2.hours.from_now.iso8601 } ], [ 400, "branch not found", { branch_id: SecureRandom.uuid } ], [ 400, "invalid coach", { coach_id: "x", branch_id: "x" } ] ].each do |status, message, to|
      to = { starts_at: @later.iso8601, **to }
      assert_refused(status, message) { ask.call(**to) }
      assert_refused(status, message) { ProviderApp::MoveSessionOrchestrator.call(provider: @academy, by: @owner, input: ProviderApp::MoveSessionInputValidator.call!(session_id: @slot.id, **to)) }
    end
    assert_refused(400, "invalid time") { ask.call(starts_at: "2030-01-01T10:00:00") } # says no zone
  end

  test "the layers that decide don't use the database" do
    four_kinds
    context = ProviderApp::SessionChangeContext.load(provider_id: @academy.id, session_id: @slot.id, coach_id: @omar.id, branch_id: @zayed.id, starts_at: @later)
    assert_no_trips do
      change = ProviderApp::SessionChangeDto.new(context, provider: @academy, now: Time.current)
      ProviderApp::MoveSessionRulesValidator.call!(change, ProviderApp::MoveSessionInputValidator.call!(session_id: @slot.id, starts_at: @later.iso8601, coach_id: @omar.id, branch_id: @zayed.id))
      settled = ProviderApp::SubscriptionService.new(change).follow_move(ProviderApp::SessionService.who_comes(change))
      given = ProviderApp::SessionService.move(change, settled.people, by: @owner, note: "rain")
      notices = ProviderApp::SessionNoticeService.new(change, by: @owner).moved(settled.people, note: "rain")
      ProviderApp::SessionChangeMapper.moved(change, given, settled, notices, by: @owner)
    end
  end
  test "A4 review: a moved session's \"needs a coach\" reminders start again from none" do
    buyer
    @slot.update_columns(needs_coach_reminded: 3)
    move(at: @later)
    assert_equal 0, @slot.reload.needs_coach_reminded
  end

end
