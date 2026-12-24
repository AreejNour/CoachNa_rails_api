require "test_helper"
require "support/give_session"

class ProviderApp::GiveSessionValidatorsTest < ActiveSupport::TestCase
  include GiveSession

  setup { make_given }

  def input(**) = ProviderApp::GiveSessionInputValidator.call!(session_id: "s", coach_id: "c", **)
  def check(**) = change(**).then { |loaded| assert_no_trips { ProviderApp::GiveSessionRulesValidator.call!(loaded) } }

  test "the note: trimmed, nothing when blank, 300 characters at most" do
    assert_equal [ "hi\nthere", nil, nil ], [ " hi\r\nthere ", "  ", nil ].map { |note| assert_no_trips { input(note: note) }.note }
    assert_equal 300, input(note: "a" * 300).note.size
    assert_refused(400, "note too long") { input(note: "a" * 301) }
  end

  test "another coach who is free may take it" do
    assert_nil check
    assert_nil check(to: @owner)
  end

  test "which refusal comes first: started, not open, the coach, busy" do
    session(coach: @omar, at: @slot.starts_at, kind: "group")
    assert_equal({ conflict: { startsAt: @slot.starts_at.iso8601, branchName: "Main" } }, assert_refused(409, "coach busy") { check }.extra)
    @omar.update!(coaches: false)
    assert_refused(400, "invalid coach") { check }
    @slot.update!(status: "cancelled")
    assert_refused(409, "session not open") { check }
    travel_to @slot.starts_at + 1.second
    assert_refused(409, "session already started") { check }
  end

  test "nobody, its own coach, or a removed one" do
    [ nil, @sara ].each { |coach| assert_refused(400, "invalid coach") { check(to: coach) } }
    @omar.update!(status: "removed")
    assert_refused(400, "invalid coach") { check }
    @slot.update!(coach_id: nil) # A4: no coach yet; the owner may take it
    assert_nothing_raised { check(to: @owner) }
  end

  test "the sport: the coach's own, never the academy's list" do
    give_sports(@omar, "tennis")
    assert_refused(400, "invalid coach") { check }
    give_sports(@omar, "football")
    assert_nil check
  end

  test "a coach CoachNa rejected can take it only while nobody is in it" do
    @omar.update!(approval_status: "rejected") # A3: a waiting coach takes clients
    assert_nil check
    seat(status: "pending_payment")
    assert_refused(400, "invalid coach") { check }
  end

  test "an empty private time isn't in the way, a held one is" do
    empty = session(coach: @omar, at: @slot.starts_at)
    assert_nil check
    empty.update!(booked_count: 1)
    assert_refused(409, "coach busy") { check }
  end
end
