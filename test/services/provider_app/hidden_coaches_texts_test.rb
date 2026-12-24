require "test_helper"
require "support/give_session"

# A1: an academy that hides its coaches: what clients are told names no coach. The words are Node's (src/notify/catalog);
# Rails' requests decide who is told and which facts (coach ids, names) the words may use.
class ProviderApp::HiddenCoachesTextsTest < ActiveSupport::TestCase
  include GiveSession

  setup do
    freeze_time
    make_given
    @client = seat.client
  end

  def hide! = @academy.update_columns(show_coaches: false)

  def to_client = OutboxMessage.all.map(&:payload).select { _1.dig("to", "type") == "client" }
  def to_staff = OutboxMessage.all.map(&:payload).select { _1.dig("to", "type") == "provider" }

  # Neither coach is named or pointed at in anything a client gets.
  def assert_no_coach(payloads)
    text = payloads.inspect
    [ "Sara", "Omar", @sara.id, @omar.id ].each { refute_includes text, _1 }
  end

  test "coaches shown: a coach change tells the client, with both coaches" do
    give
    assert_equal [ "session.coach_changed.client" ], to_client.map { _1["type"] }
    assert_includes to_client.inspect, "Sara"
    assert_includes to_client.inspect, @omar.id
  end

  test "coaches hidden: a coach change tells the client nothing; the staff still hear it" do
    hide!
    give
    assert_empty to_client
    assert_equal %w[session.assigned.staff session.unassigned.staff], to_staff.map { _1["type"] }.sort
  end

  test "coaches shown: a move with a new coach names the new coach to the client" do
    move(coach: @omar)
    moved = to_client.select { _1["type"] == "session.rescheduled.client" }
    assert_equal 1, moved.size
    assert_equal @omar.id, moved.first.dig("facts", "newCoachId")
  end

  test "coaches hidden: a move with a new coach tells the client the new time, with no coach" do
    hide!
    move(coach: @omar)
    moved = to_client.select { _1["type"] == "session.rescheduled.client" }
    assert_equal 1, moved.size
    assert_no_coach(to_client)
    assert(to_staff.any? { _1.dig("to", "id") == @omar.id }, "the new coach still hears it")
  end

  test "coaches hidden: a move that keeps the coach names no coach to the client" do
    hide!
    move
    assert_equal [ "session.rescheduled.client" ], to_client.map { _1["type"] }
    assert_no_coach(to_client)
  end

  # Guard: the replacement texts are worded by Node (catalog/replacements.ts); the client's request carries no coach.
  test "coaches hidden: a replacement's client request carries no coach" do
    hide!
    booking = Booking.find_by!(client_id: @client.id, slot_id: @slot.id)
    request = SessionReplacementRequest.create!(booking: booking, provider: @academy, client: @client, requested_by_type: "staff", requested_by_id: @sara.id,
                                                starts_at: 4.days.from_now, ends_at: 4.days.from_now + 1.hour, status: "pending", early: true, cancel_kind: "staff")
    requests = ProviderApp::ReplacementNotify.requests("withdrawn", request)
    assert_no_coach(requests.select { _1.dig(:to, :type) == "client" })
  end
end
