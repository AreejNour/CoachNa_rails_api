require "test_helper"
require "support/admin_weekly_times"

class Admin::ChangeWeeklyTimeOrchestratorTest < ActiveSupport::TestCase
  include AdminWeeklyTimes

  Writer = ProviderApp::WeeklyTimesWriter
  MOST = 13 # 12, and the "same start" read (S-Q3, approved 2026-12-24) when a time is added or moved

  setup do
    travel_to ZONE.local(2026, 12, 1, 12, 0) # a Tuesday
    make_place
  end

  # Runs `meanwhile` just before each of the first `times` saves. Returns how many times it saved.
  def saves(meanwhile, times: 1)
    real, count = Writer.method(:save!), 0
    swap_method(Writer, :save!, lambda { |rows|
      count += 1
      meanwhile.call if count <= times
      real.call(rows)
    }) { yield }
    count
  end

  test "a new group gets its sessions, the booked hours of its coach excepted" do
    date = Time.current.in_time_zone(ZONE).to_date.then { |today| (1..7).map { today + _1 }.find(&:sunday?) }
    book(session(at: ZONE.local(date.year, date.month, date.day, 17)))
    saved = change(:create)
    rule = AvailabilityRule.find(saved.time.id)
    assert_equal [ @sara.id, "group", 0, "17:00", 8, true ], [ rule.coach_id, rule.kind, rule.weekday, rule.start_time.strftime("%H:%M"), rule.capacity, rule.published ]
    assert_equal({ "open" => 7, "cancelled" => 1 }, coming(rule).map(&:status).tally)
    assert_nil saved.other_time
  end

  test "an edit saves the type of time too, for it and for its sessions" do
    rule = weekly_with_sessions
    change(:update, rule, kind: "private")
    assert_equal [ "private", nil, [ [ "private", 1 ] ] ], [ rule.reload.kind, rule.capacity, coming(rule).map { [ _1.kind, _1.capacity ] }.uniq ]
    change(:update, rule, kind: "group", capacity: "6")
    assert_equal [ "group", 6, [ [ "group", 6 ] ] ], [ rule.reload.kind, rule.capacity, coming(rule).map { [ _1.kind, _1.capacity ] }.uniq ]
  end

  test "publish, unpublish and remove" do
    rule = weekly(published: false)
    change(:publish, rule)
    assert_equal [ true, 8 ], [ rule.reload.published, coming(rule).size ]
    book(booked = coming(rule).first)
    change(:unpublish, rule)
    assert_equal [ false, [ booked.id ] ], [ rule.reload.published, coming(rule).map(&:id) ]
    assert_nil change(:destroy, rule).time
    assert_not AvailabilityRule.exists?(rule.id)
    assert_equal [ nil, booked.starts_at, "open" ], booked.reload.then { [ _1.rule_id, _1.rule_starts_at, _1.status ] }
  end

  test "stopping or removing one leaves the coach's other times alone" do
    rule, other = weekly_with_sessions, weekly_with_sessions(weekday: 1)
    before = [ other.reload.attributes, coming(other).map(&:attributes) ]
    change(:unpublish, rule)
    change(:destroy, rule)
    assert_equal before, [ other.reload.attributes, coming(other).map(&:attributes) ]
  end

  test "the other time at that hour, with its branch" do
    other = weekly(branch: @zayed, at: "17:30", to: "18:30")
    saved = change(:create)
    assert_equal [ other.id, "Zayed" ], [ saved.other_time.id, saved.other_branch.name ]
  end

  test "as many queries with a few booked sessions as with 100, and never more than #{MOST}" do
    # One start per time (S-Q3): `many` a day later, so neither takes the other's start.
    few, many = weekly_with_sessions(weekday: 1), weekly_with_sessions(weekday: 2)
    100.times { |n| book(session(many, at: ZONE.local(2027, 2, 2) + n.hours)) }
    [ 16, 20 ].each { |hour| book(session(few, at: ZONE.local(2027, 2, 1, hour))) } # one on the edited hour and one off it, as among the 100
    %i[create update unpublish publish destroy].each do |action|
      counts = [ few, many ].each_with_index.map do |rule, index|
        rule = action == :create ? nil : AvailabilityRule.find(rule.id)
        place, input = Provider.find(@provider.id), (read_form(rule, **(rule ? { start_time: "16:00" } : { weekday: (index + 3).to_s })) if %i[create update].include?(action))
        trips { Admin::ChangeWeeklyTimeOrchestrator.call(provider: place, action: action, time: rule, input: input) }.size
      end
      assert_equal counts.first, counts.last, action
      assert_operator counts.first, :<=, MOST, action
    end
  end

  test "another edit between the read and the save: read again, and both are kept" do
    rule = weekly_with_sessions
    count = saves(-> { rule.reload.update!(member_seats: 4) }) { change(:update, rule, capacity: "5") }
    assert_equal 2, count
    assert_equal [ 5, 4 ], [ rule.reload.capacity, rule.member_seats ]
  end

  test "a client books a session we were about to delete: it stays, and takes nobody new" do
    rule = weekly_with_sessions
    slot = coming(rule).first
    assert_equal 2, saves(-> { book(slot) }) { change(:update, rule, start_time: "19:00", end_time: "20:00") }
    assert_equal [ 1, Time.current ], [ slot.reload.booked_count, slot.closed_at ]
  end

  test "somebody gives it another coach before we publish: read again for that coach" do
    rule = weekly(published: false)
    stale = AvailabilityRule.find(rule.id)
    rule.update!(coach: @owner)
    book(busy = session(coach: @owner, at: ZONE.local(2026, 12, 6, 17))) # A4: the owner's own session carries the owner's id
    Admin::ChangeWeeklyTimeOrchestrator.call(provider: @provider, action: :publish, time: stale)
    assert_equal [ @owner.id ], coming(rule).map(&:coach_id).uniq
    assert_equal "cancelled", coming(rule).find { _1.starts_at == busy.starts_at }.status
  end

  test "changed again and again: told after the third time, with nothing saved" do
    rule = weekly_with_sessions
    count = 0
    assert_refused(409, "schedule changed, try again") do
      saves(-> { count += 1; rule.reload.update!(note: count.to_s) }, times: 9) { change(:update, rule, capacity: "5") }
    end
    assert_equal [ 3, 8 ], [ count, rule.reload.capacity ]
  end

  test "removed by somebody else meanwhile" do
    rule = weekly
    stale = AvailabilityRule.find(rule.id)
    rule.destroy!
    assert_refused(404, "weekly time not found") { Admin::ChangeWeeklyTimeOrchestrator.call(provider: @provider, action: :unpublish, time: stale) }
    rule = weekly
    assert_refused(404, "weekly time not found") { saves(-> { AvailabilityRule.where(id: rule.id).delete_all }) { change(:unpublish, rule) } }
  end

  test "refused: nothing is saved" do
    rule = weekly_with_sessions
    assert_no_difference([ "AvailabilityRule.count", "SessionSlot.count" ]) { assert_refused(409, "coach not at this branch") { change(:update, rule, coach_id: @omar.id) } }
    assert_equal @sara.id, rule.reload.coach_id
  end
end
