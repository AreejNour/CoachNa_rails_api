require "test_helper"
require "support/weekly_times"

# C Task 4: PUT /provider/sessions/:id/reopen — the owner opens an empty, decided session of an open weekly time again (its next
# booking decides it afresh). A booked one, a fixed time's, a started one: 409; another place's: 404.
class ProviderApp::SessionReopenTest < ActionDispatch::IntegrationTest
  include WeeklyTimes

  setup do
    skip "migration 0134 not applied" unless ProviderApp::OpenTimes.ready?
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
    @open = weekly(kind: "group", kinds: %w[private group], audiences: %w[mixed women], at_once: 2, group_size: 6, capacity: 6)
  end

  def reopen(slot, as: @owner)
    put "/provider/sessions/#{slot.id}/reopen", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(as.id)}" }, as: :json
  end

  def decided(rule = @open, **attrs) = session(rule, kind: "group", audience: "women", capacity: 6, decided_at: 1.hour.ago, **attrs)

  test "an empty decided session of an open time opens again" do
    slot = decided
    reopen(slot)
    assert_response :ok
    assert_equal [ nil, nil, nil, 0 ], slot.reload.then { [ _1.kind, _1.audience, _1.decided_at, _1.capacity ] }
    body = response.parsed_body["data"]["session"]
    assert_equal [ slot.id, false, true ], [ body["slotId"], body["decided"], body["openTime"] ]
  end

  test "one already undecided is answered as it is" do
    slot = session(@open, kind: nil, audience: nil, capacity: 0, decided_at: nil)
    reopen(slot)
    assert_response :ok
  end

  test "a booked one, a fixed time's and one that started are refused; nothing changes" do
    booked = decided
    book(booked)
    reopen(booked)
    assert_response :conflict
    fixed = decided(weekly(kind: "group", capacity: 6, weekday: 3), audience: "mixed")
    reopen(fixed)
    assert_response :conflict
    started = decided(at: 10.minutes.ago)
    reopen(started)
    assert_response :conflict
    [ booked, fixed, started ].each { assert_not_nil _1.reload.kind }
  end

  test "another place's session is not found; an academy coach may not reopen" do
    mine = decided
    other = Provider.create!(name: "Other", kind: "academy", status: "approved")
    stranger = GymUser.create!(provider: other, name: "X", phone: phone, password_hash: HASH, is_owner: true, status: "active")
    reopen(mine, as: stranger)
    assert_response :not_found
    reopen(mine, as: @sara)
    assert_response :forbidden
    assert_not_nil mine.reload.kind
  end
end
