require "test_helper"
require "support/trips"

class Admin::WeeklyTimeInputValidatorTest < ActiveSupport::TestCase
  include Trips

  GOOD = { branch_id: "B", coach_id: "C", kind: "group", weekday: "1", start_time: "17:00", end_time: "18:30", capacity: "8", member_seats: "2", audience: "women",
           sport: "swimming", note: " Bring a towel ", published: "1" }.freeze

  def read(academy: true, **changes) = assert_no_trips { Admin::WeeklyTimeInputValidator.call!(GOOD.merge(changes), academy: academy) }

  def refused(field, **changes)
    error = assert_raises(ApiError) { read(**changes) }
    assert_equal [ 400, "validation failed", field ], [ error.status, error.message, error.field ], changes.inspect
  end

  test "a good form" do
    assert_equal({ branch_id: "b", coach_id: "c", kind: "group", weekday: 1, from: 1020, to: 1110, capacity: 8, member_seats: 2, note: "Bring a towel", published: true,
                   audience: "women", sport: "swimming", whole_place: false, covered: nil, choices: nil, set_id: nil, set_with: [], decide_later: false }, read.to_h) # C: no open part sent; sets: none
  end

  test "what isn't sent is nil, so the time keeps what it has" do
    assert_equal [ nil, nil, nil, nil, false ], read(member_seats: "", audience: "", sport: nil, note: "  ", published: "0").to_h.values_at(:member_seats, :audience, :sport, :note, :published)
  end

  test "only an academy chooses a coach; nobody is the owner" do
    assert_nil read(academy: false).coach_id
    assert_nil read(coach_id: "").coach_id
  end

  test "a private time has no seats, whatever was typed" do
    assert_equal [ nil, nil ], read(kind: "private", capacity: "x", member_seats: "-1").to_h.values_at(:capacity, :member_seats)
  end

  test "numbers in Arabic digits, and times with seconds" do
    read = read(capacity: "١٢", weekday: "٣", start_time: "17:00:00", end_time: " 18:00 ")
    assert_equal [ 12, 3, 1020, 1080 ], [ read.capacity, read.weekday, read.from, read.to ]
  end

  test "each wrong value names its field" do
    refused(:kind, kind: "class")
    refused(:kind, kind: nil)
    [ "7", "-1", "", nil, "x" ].each { refused(:weekday, weekday: _1) }
    [ "", "25:00", "5pm", nil ].each { refused(:start_time, start_time: _1) }
    [ "", "17:00", "16:00", "24:30" ].each { refused(:end_time, end_time: _1) }
    [ "-1", "x", "1.5" ].each { refused(:member_seats, member_seats: _1) }
    [ "", "x", "-1", "999" ].each { refused(:capacity, capacity: _1) } # 999 and the 2 kept seats are over 1000
    refused(:capacity, capacity: "0", member_seats: "0")
    refused(:capacity, capacity: "0", member_seats: "")
    refused(:note, note: "x" * 281)
    refused(:audience, audience: "everyone")
    refused(:sport, sport: "chess boxing")
  end

  test "the limits themselves are fine" do
    assert_equal [ 0, 1 ], read(capacity: "0", member_seats: "1").then { [ _1.capacity, _1.member_seats ] }
    assert_equal 998, read(capacity: "998").capacity
    assert_equal 280, read(note: "x" * 280).note.length
  end
end
