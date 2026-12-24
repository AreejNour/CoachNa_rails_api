require "test_helper"
require "support/weekly_times"
require "support/give_session"

# Sessions at once, Tasks 3 and 5 (docs/superpowers/plans/2026-12-24-sessions-at-once-sets.md): the session makers make one session
# per weekly time and date; the session list says each session's set and place (the owner's week shows them together), and whose
# booking decided it; a session can't be given to a coach who has another session of the same set.
class ProviderApp::SessionSetsReadersTest < ActiveSupport::TestCase
  include WeeklyTimes
  include ChangesSessions

  setup do
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
    CoachBranch.find_or_create_by!(gym_user_id: @omar.id, branch_id: @main.id)
  end

  def set_of_three
    sessions = [ { ruleIds: [], coachId: @sara.id, kinds: %w[group], audiences: %w[mixed], groupSize: 6, memberSeats: 0 },
                 { ruleIds: [], coachId: @omar.id, kinds: %w[group], audiences: %w[women], groupSize: 4, memberSeats: 0 },
                 { ruleIds: [], coachId: nil, kinds: %w[private group], audiences: %w[mixed women], groupSize: 6, memberSeats: 0 } ]
    save(groups: [ { ruleIds: [], branchId: @main.id, weekdays: [ 0 ], startTime: "17:00", endTime: "18:00", sport: "swimming", sessions: sessions } ])
    AvailabilityRule.where(provider_id: @provider.id).order(:set_place).to_a
  end

  def row(slot)
    loaded = ProviderApp::SessionListContext.one(provider_id: @provider.id, session_id: slot.id)
    ProviderApp::SessionRowDto.call(loaded.sessions.first, loaded.owner)
  end

  test "the session maker makes one session per weekly time and date: a set of 3 gives 3 per date, a single time 1" do
    rules = set_of_three
    single = weekly(at: "19:00", to: "20:00")
    SessionSlot.where(rule_id: rules.map(&:id)).delete_all
    rules.each { ProviderApp::SlotGenerator.materialize_rule(_1) }
    ProviderApp::SlotGenerator.materialize_rule(single)
    by_date = SessionSlot.where(rule_id: rules.map(&:id)).group_by(&:starts_at)
    assert_equal [ 3 ], by_date.values.map(&:size).uniq
    assert_equal [ 1 ], SessionSlot.where(rule_id: rules.map(&:id) + [ single.id ]).distinct.pluck(:place)
    assert_equal [ 1 ], SessionSlot.where(rule_id: single.id).group(:starts_at).count.values.uniq
    # Again: nothing more.
    assert_no_difference(-> { SessionSlot.count }) { rules.each { ProviderApp::SlotGenerator.materialize_rule(_1) } }
  end

  test "a weekly time with at_once 2 (before 0136 split it) still makes one session per date" do
    rule = weekly(kinds: %w[group], audiences: %w[mixed], at_once: 2, group_size: 8)
    ProviderApp::SlotGenerator.materialize_rule(rule)
    assert_equal [ 1 ], SessionSlot.where(rule_id: rule.id).group(:starts_at).count.values.uniq
  end

  test "the session list says each session's set and place, and nothing for a time with one session" do
    rules = set_of_three
    single = weekly_with_sessions(at: "19:00", to: "20:00")
    rows = rules.map { row(coming(_1).first) }
    assert_equal [ [ rules.first.set_id, 1 ], [ rules.first.set_id, 2 ], [ rules.first.set_id, 3 ] ], rows.map { _1.values_at(:setId, :setPlace) }
    assert_equal [ nil, nil ], row(coming(single).first).values_at(:setId, :setPlace)
    assert_equal [ true, true, false ], rows.map { _1[:decided] }
    assert_equal [ false, true ], [ rows.first[:coachToBeChosen], rows.last[:coachToBeChosen] ], "Decide later: the academy chooses"
  end

  test "decidedBy: the first name of whom the deciding booking was for, on a set's open session" do
    open = set_of_three.last
    slot = coming(open).first
    slot.update_columns(kind: "group", audience: "women", capacity: 6, decided_at: Time.current)
    travel 1.second
    book(slot)
    assert_equal [ "group", "Nour", 3 ], row(slot).values_at(:kind, :decidedBy, :setPlace)
  end

  test "giving a session to a coach who has another session of the same set is refused: busy at that hour" do
    first, second, = set_of_three
    error = assert_raises(ApiError) { give_session(@provider, coming(first).first, by: @owner, to: @omar) }
    assert_equal [ 409, "coach busy" ], [ error.status, error.message ]
    assert_equal @sara.id, coming(first).first.reload.coach_id
    assert_equal @omar.id, second.coach_id
  end
end
