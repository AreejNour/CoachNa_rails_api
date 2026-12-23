require "test_helper"
require "support/give_session"

class ProviderApp::CancelSessionValidatorsTest < ActiveSupport::TestCase
  include GiveSession

  setup { make_given }

  def check(by: @owner, leaving: false)
    context = ProviderApp::SessionChangeContext.load(provider_id: @academy.id, session_id: @slot.id, cancelling: true)
    change = ProviderApp::SessionChangeDto.new(context, provider: @academy, now: Time.current)
    input = ProviderApp::CancelSessionInputValidator.call!(session_id: @slot.id, leaving: leaving)
    assert_no_trips { ProviderApp::CancelSessionRulesValidator.call!(change, input, by: by) }
  end

  test "the reason: trimmed, nothing when blank, 300 characters at most" do
    read = ->(reason) { assert_no_trips { ProviderApp::CancelSessionInputValidator.call!(session_id: "s", reason: reason) }.reason }
    assert_equal [ "hi\nthere", nil, nil, 300 ], [ read.(" hi\r\nthere "), read.("  "), read.(nil), read.("a" * 300).size ]
    assert_refused(400, "reason too long") { read.("a" * 301) }
  end

  test "which refusal comes first: started, not open, then who may lose it" do
    seat(status: "pending_payment")
    @slot.update!(coach_id: @owner.id, status: "cancelled")
    travel_to @slot.starts_at + 1.second do
      assert_refused(409, "session already started") { check(leaving: true) }
    end
    assert_refused(409, "session not open") { check(leaving: true) }
    @slot.update!(status: "open")
    assert_refused(422, "not a leaving coach") { check(leaving: true) }
    assert_nil check
  end

  test "a leaving coach's: an academy's, with a coach who isn't the owner" do
    seat
    assert_nil check(leaving: true)
    @slot.update!(coach_id: nil)
    assert_refused(422, "not a leaving coach") { check(leaving: true) }
    @slot.update!(coach_id: @sara.id)
    @academy.update!(kind: "trainer")
    assert_refused(422, "not a leaving coach") { check(leaving: true) }
  end

  test "with clients in it or empty: the owner and an admin may cancel" do
    admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    assert_nil check
    seat
    [ @owner, admin ].each { |by| assert_nil check(by: by) }
  end
end
