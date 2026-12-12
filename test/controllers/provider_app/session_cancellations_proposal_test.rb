require "test_helper"
require_relative "../../support/replacement_fixtures"

# POST /provider/sessions/:slot_id/cancel with a `proposal`: the staff side of "cancel and propose a new time".
class ProviderApp::SessionCancellationsProposalTest < ActionDispatch::IntegrationTest
  include ReplacementFixtures

  setup do
    build_academy
    @client = make_client
    @package_ends = 3.days.from_now.change(usec: 0)
    @package = make_sub(@client, used: 3, ends_at: @package_ends)
    @payment = pay(@package)
    @start = 2.5.days.from_now.change(usec: 0)
    @slot = SessionSlot.create!(provider: @academy, branch: @branch, coach_id: @sara.id, kind: "private", starts_at: 2.days.from_now.change(usec: 0),
                                ends_at: 2.days.from_now.change(usec: 0) + 1.hour, capacity: 1, booked_count: 1)
    @booking = Booking.create!(client: @client, slot: @slot, provider: @academy, subscription_id: @package.id, party_size: 1, status: "booked")
  end

  def data = response.parsed_body["data"]
  def error = response.parsed_body["error"]

  def cancel(slot = @slot, proposal: nil, user: @owner, **extra)
    body = { reason: "Sick coach", **extra }
    body[:proposal] = proposal if proposal
    post "/provider/sessions/#{slot.id}/cancel", params: body, headers: auth(user), as: :json
  end

  def proposal(at = @start, note = "Pool is free then")
    { startsAt: at.iso8601, note: note }
  end

  test "cancel with a proposal: booking cancelled by staff, slot cancelled, settlement deferred, request created, client told" do
    freeze = Time.current
    assert_difference -> { SessionReplacementRequest.count } => 1 do
      cancel proposal: proposal
    end
    assert_response :ok
    assert_equal "cancelled", data["session"]["status"]

    @booking.reload
    assert_equal [ "cancelled", "staff" ], [ @booking.status, @booking.cancelled_by ]
    assert_operator @booking.cancelled_at, :>=, freeze
    assert_equal "cancelled", @slot.reload.status
    assert_equal @owner.id, @slot.cancelled_by

    assert_equal 3, @package.reload.sessions_used # nothing returned yet
    assert_equal @package_ends.to_i, @package.ends_at.to_i
    assert_nil @payment.reload.refund_needed_at

    req = SessionReplacementRequest.sole
    assert_equal [ "pending", "staff", @owner.id, "staff", true, "Pool is free then", @booking.id, @client.id, @academy.id ],
                 [ req.status, req.requested_by_type, req.requested_by_id, req.cancel_kind, req.early, req.note, req.booking_id,
                   req.client_id, req.provider_id ]
    assert_equal @start, req.starts_at
    assert_equal @start + 1.hour, req.ends_at
    assert_equal req.id, data["replacement"]["id"]

    note = client_notes(@client, "session_replacement_proposed").sole
    assert_equal "training_bookings", note.data["screen"]
    assert_includes note.body_en, "suggests"
    assert_includes note.body_en, "Note: Pool is free then"
    assert_empty client_notes(@client, "session_cancelled") # one notice, not two
    assert_equal 1, OutboxMessage.where(kind: "push").select { _1.payload.dig("recipient", "type") == "client" }.size
  end

  test "the coach is pushed when the owner cancels with a proposal (as without one)" do
    cancel proposal: proposal
    assert_equal [ @sara.id ], staff_pushes.map { _1.payload.dig("recipient", "id") }
  end

  test "a request nobody answers or the client declines settles later with +7 days; settling twice is a no-op" do
    cancel proposal: proposal
    req = SessionReplacementRequest.sole
    now = Time.current

    ProviderApp::Replacement.resolve!(req, "declined", actor: { type: "client", id: @client.id }, now: now)
    @package.reload
    assert_equal 2, @package.sessions_used
    assert_operator @package.ends_at, :>=, now + 7.days - 1.second
    assert_equal "declined", req.reload.status

    ends = @package.ends_at
    result = ProviderApp::Replacement.resolve!(req, "expired", actor: nil, now: now + 1.minute)
    assert_equal false, result[:changed]
    assert_equal 2, @package.reload.sessions_used
    assert_equal ends, @package.ends_at
    assert_equal "declined", req.reload.status
  end

  test "staff proposal on a single session: decline flags the payment once" do
    single = make_sub(@client, package: false)
    paid = pay(single)
    @booking.update!(subscription_id: single.id)
    cancel proposal: proposal
    assert_nil paid.reload.refund_needed_at
    req = SessionReplacementRequest.sole
    ProviderApp::Replacement.resolve!(req, "declined", actor: { type: "client", id: @client.id }, now: Time.current)
    assert_not_nil paid.reload.refund_needed_at
  end

  test "without a proposal nothing changes: booking stays booked, settlement runs now, no request" do
    assert_no_difference -> { SessionReplacementRequest.count } do
      cancel
    end
    assert_response :ok
    assert_nil data["replacement"]
    @booking.reload
    assert_equal [ "booked", nil, nil ], [ @booking.status, @booking.cancelled_by, @booking.cancelled_at ]
    assert_equal 2, @package.reload.sessions_used
    assert_equal 1, client_notes(@client, "session_cancelled").count
  end

  test "a group session proposal is 422 and nothing changes" do
    group = SessionSlot.create!(provider: @academy, branch: @branch, kind: "group", starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 5)
    assert_no_difference [ -> { SessionReplacementRequest.count }, -> { Notification.count } ] do
      cancel group, proposal: proposal
    end
    assert_response :unprocessable_entity
    assert_equal "open", group.reload.status
  end

  test "proposal time must be 1 hour to 30 days ahead with a zone; note at most 300; not after the package ends" do
    [ 30.minutes.from_now, 31.days.from_now ].each do |bad|
      cancel proposal: proposal(bad)
      assert_response :bad_request
      assert_equal "invalid time", error
    end
    cancel proposal: { startsAt: "2030-01-01T10:00:00", note: nil }
    assert_response :bad_request
    cancel proposal: proposal(@start, "x" * 301)
    assert_response :bad_request
    assert_equal "note too long", error
    cancel proposal: proposal(@package.ends_at + 1.day)
    assert_response :bad_request
    assert_equal "after package ends", error
    assert_equal "open", @slot.reload.status
    assert_equal 0, SessionReplacementRequest.count

    cancel proposal: proposal(@start, "x" * 300)
    assert_response :ok
  end

  test "a clash with the coach's other session is 409 and nothing is cancelled" do
    SessionSlot.create!(provider: @academy, branch: @branch, coach_id: @sara.id, kind: "private", starts_at: @start + 15.minutes,
                        ends_at: @start + 75.minutes, capacity: 1)
    cancel proposal: proposal
    assert_response :conflict
    assert_equal "coach busy", error
    assert_equal "open", @slot.reload.status
    assert_equal "booked", @booking.reload.status
  end

  test "proposing a time that overlaps the cancelled session itself is allowed" do
    cancel proposal: proposal(@slot.starts_at + 30.minutes)
    assert_response :ok
  end

  test "a proposal needs a booked client" do
    empty = SessionSlot.create!(provider: @academy, branch: @branch, kind: "private", starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 1)
    cancel empty, proposal: proposal
    assert_response :unprocessable_entity
    assert_equal "open", empty.reload.status
  end

  test "a malformed proposal is 400" do
    post "/provider/sessions/#{@slot.id}/cancel", params: { proposal: "tomorrow" }, headers: auth(@owner), as: :json
    assert_response :bad_request
    assert_equal "open", @slot.reload.status
  end
end
