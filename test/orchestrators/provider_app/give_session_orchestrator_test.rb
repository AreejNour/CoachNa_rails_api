require "test_helper"
require "support/give_session"

class ProviderApp::GiveSessionOrchestratorTest < ActiveSupport::TestCase
  include GiveSession

  Writer = ProviderApp::SessionChangeWriter

  setup do
    freeze_time
    make_given
  end

  test "as many trips for one client as for a hundred, sending included" do
    seat
    one = trips { give }.size
    99.times { seat }
    assert_equal one, trips { assert_equal 100, give(to: @sara).notified }.size
    assert_operator one, :<=, 17 # login is 2 more, empty times to cancel 1 or 2 more
  end

  test "the session is given, and the empty time under it goes" do
    empty = session(coach: @omar, at: @slot.starts_at)
    result = give(note: "ill")
    assert_equal [ @omar.id, "Sara", "ill", Time.current ], [ result.session.coach_id, result.session.coach_changed_from_name, result.session.coach_change_note, @slot.reload.updated_at ]
    assert_equal [ "cancelled", Time.current ], [ empty.reload.status, empty.cancelled_at ]
  end

  # Runs `meanwhile` between the read and the write, the first `times` times. Returns how many times it wrote.
  def interrupted(meanwhile, times: 1)
    real, count = Writer.method(:save!), 0
    swap_method(Writer, :save!, ->(rows) { (count += 1) <= times && meanwhile.call; real.call(rows) }) { yield }
    count
  end

  test "a client who books meanwhile is told too" do
    result = nil
    assert_equal 2, interrupted(-> { seat }) { result = give }
    assert_equal 1, result.notified
    assert_equal 1, OutboxMessage.where(kind: "notify").count { _1.payload.dig("to", "type") == "client" }
  end

  test "the new coach gets a session at that hour meanwhile" do
    interrupted(-> { session(coach: @omar, at: @slot.starts_at, kind: "group") }) { assert_refused(409, "coach busy") { give } }
    assert_equal [ @sara.id, 0 ], [ @slot.reload.coach_id, OutboxMessage.count ]
  end

  test "the empty time is booked meanwhile, or a new one appears" do
    empty = session(coach: @omar, at: @slot.starts_at)
    interrupted(-> { seat(empty) }) { assert_refused(409, "coach busy") { give } }
    assert_equal "open", empty.reload.status
    SessionSlot.where(id: empty.id).update_all(booked_count: 0)
    late = nil
    assert_equal 2, interrupted(-> { late = session(coach: @omar, at: @slot.starts_at + 30.minutes) }) { give }
    assert_equal %w[cancelled cancelled], [ empty, late ].map { _1.reload.status }
  end

  test "moved meanwhile: not the session that was given" do
    interrupted(-> { @slot.update!(starts_at: @slot.starts_at + 1.day, ends_at: @slot.ends_at + 1.day) }) { assert_refused(409, "session not open") { give } }
    assert_equal @sara.id, @slot.reload.coach_id
  end

  test "moved since the list it was chosen from" do
    input = ProviderApp::GiveSessionInputValidator.call!(session_id: @slot.id, coach_id: @omar.id)
    assert_refused(409, "session not open") { ProviderApp::GiveSessionOrchestrator.call(provider: @academy, by: @owner, input: input, starts_at: @slot.starts_at - 1.day) }
  end

  test "the new coach is removed, or stops teaching it, meanwhile" do
    @academy.sport_ids = []
    @omar.sport_ids = [ sport_id("football") ]
    interrupted(-> { @omar.sport_ids = [ sport_id("tennis") ] }) { assert_refused(400, "invalid coach") { give } }
    @omar.sport_ids = [ sport_id("football") ]
    interrupted(-> { @omar.update!(status: "removed") }) { assert_refused(400, "invalid coach") { give } }
    assert_equal [ @sara.id, 0 ], [ @slot.reload.coach_id, OutboxMessage.count ]
  end

  test "three tries at most, and nothing is left behind" do
    tries = interrupted(-> { SessionSlot.where(id: @slot.id).update_all("booked_count = booked_count + 1") }, times: 9) { assert_refused(409, "session not open") { give } }
    assert_equal [ 3, 0, 0 ], [ tries, OutboxMessage.count, Notification.count ]
  end
end
