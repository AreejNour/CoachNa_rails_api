require "test_helper"
require "support/weekly_times"

# C Task 6: the owner's session rows and slots say whether a session is decided yet, whether its weekly time leaves something
# open, its place, and whose booking decided it.
class ProviderApp::SessionListOpenTimesTest < ActiveSupport::TestCase
  include WeeklyTimes

  setup do
    skip "migration 0134 not applied" unless ProviderApp::OpenTimes.ready?
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
    @open = weekly(kind: "group", kinds: %w[private group], audiences: %w[mixed women], at_once: 2, group_size: 6, capacity: 6)
  end

  def row(slot)
    loaded = ProviderApp::SessionListContext.one(provider_id: @provider.id, session_id: slot.id)
    ProviderApp::SessionRowDto.call(loaded.sessions.first, loaded.owner)
  end

  test "an undecided session: no kind or audience, not decided, of an open time, its place" do
    slot = session(@open, kind: nil, audience: nil, capacity: 0, decided_at: nil, place: 2)
    assert_equal [ nil, nil, false, true, 2, nil, nil ], row(slot).values_at(:kind, :audience, :decided, :openTime, :place, :decidedAt, :decidedBy)
    assert_equal [ nil, false, true, 2 ], ProviderApp::SlotJson.call(SessionSlot.includes(:rule).find(slot.id)).values_at(:kind, :decided, :openTime, :place)
  end

  test "decided by the first booking made since: the client's first name, or the child's" do
    slot = session(@open, kind: "group", audience: "women", capacity: 6, decided_at: 1.minute.ago)
    travel 1.second
    child = ClientChild.create!(client: @client, first_name: "Lina", date_of_birth: Date.new(2018, 1, 1), gender: "female")
    first = book(slot)
    first.update_columns(child_id: child.id)
    travel 1.second
    book(slot)
    assert_equal [ "group", true, "Lina" ], row(slot).values_at(:kind, :decided, :decidedBy)
    first.update_columns(status: "cancelled")
    assert_nil row(slot)[:decidedBy] # that booking has left
  end

  test "a fixed time's session is decided, of no open time, decided by nobody shown" do
    slot = session(weekly(kind: "group", capacity: 6, weekday: 3), kind: "group", audience: "mixed", capacity: 6, decided_at: 1.minute.ago)
    book(slot)
    assert_equal [ "group", true, false, 1, nil ], row(slot).values_at(:kind, :decided, :openTime, :place, :decidedBy)
  end
end
