require "test_helper"
require "support/weekly_times"

# Sessions at once, Task 2 (docs/superpowers/plans/2026-12-24-sessions-at-once-sets.md): the owner saves one time with several
# sessions, each set on its own (type, who it's for, seats, coach). Each session is its own weekly time; the rows of one time
# share `set_id`, in the order `set_place`. The request is the plan's Interfaces: a group entry with `sessions` (2-20) and,
# for an existing set, `setId`; the entry's own coach, audience, seats and member seats are not sent.
class ProviderApp::SaveSessionSetTest < ActiveSupport::TestCase
  include WeeklyTimes

  setup do
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
    @provider.update!(audiences: %w[mixed women men]) if @provider.respond_to?(:audiences=)
    CoachBranch.find_or_create_by!(gym_user_id: @omar.id, branch_id: @main.id)
  end

  # ---- What the coach app sends

  # One session of the set. `kinds` both = Client chooses; several `audiences` = First booking decides.
  def one(coach: nil, kinds: %w[group], audiences: %w[mixed], size: 6, members: 0, of: [], **attrs)
    { ruleIds: of.map { _1.respond_to?(:id) ? _1.id : _1 }, coachId: coach&.id, kinds: kinds, audiences: audiences,
      groupSize: (size unless kinds == %w[private]), memberSeats: members, **attrs }
  end

  # The shared part: branch, sport, weekdays, start and end (= start + length). The entry's ruleIds are every row of the set.
  def ask_set(sessions, weekdays: [ 0 ], at: "17:00", to: "18:00", branch: @main, set_id: nil)
    { ruleIds: sessions.flat_map { _1[:ruleIds] }, branchId: branch&.id, weekdays: weekdays, startTime: at, endTime: to, sport: "swimming",
      sessions: sessions, setId: set_id }.compact
  end

  def three = [ one(coach: @sara), one(coach: @omar, audiences: %w[women], size: 4, members: 1), one(kinds: %w[private group], audiences: %w[mixed women]) ]

  # Read past the query cache: the writer's statements don't clear it.
  def rows = AvailabilityRule.uncached { AvailabilityRule.where(provider_id: @provider.id).order(:branch_id, :set_place).to_a }
  def set_rows = rows.select(&:set_id)

  def refused(status, message, &)
    error = assert_raises(ApiError, &)
    assert_equal [ status, message ], [ error.status, error.message ]
    error
  end

  # ---- Saving a set

  test "a set of 3 saves 3 weekly times with one set_id, set_place 1..3, each its own session" do
    save(groups: [ ask_set(three) ])
    saved = rows
    assert_equal 3, saved.size
    assert_equal 1, saved.map(&:set_id).uniq.size
    assert_not_nil saved.first.set_id
    assert_equal [ 1, 2, 3 ], saved.map(&:set_place)
    assert_equal [ [ @main.id, 0, "17:00", "18:00", 1 ] ], saved.map { [ _1.branch_id, _1.weekday, _1.start_time.strftime("%H:%M"), _1.end_time.strftime("%H:%M"), _1.at_once ] }.uniq
    assert_equal [ @sara.id, @omar.id, nil ], saved.map(&:coach_id)
    assert_equal [ [ %w[group], %w[mixed], 6, 0 ], [ %w[group], %w[women], 4, 1 ], [ %w[private group], %w[mixed women], 6, 0 ] ],
                 saved.map { [ _1.kinds, _1.audiences, _1.group_size, _1.member_seats ] }
    saved.each do |row|
      sessions = coming(row)
      assert_equal 8, sessions.size, "one session per date for each session of the set"
      assert_equal [ 1 ], sessions.map(&:place).uniq
      assert_equal [ row.coach_id ], sessions.map(&:coach_id).uniq
    end
    assert_equal [ [ nil, nil, 0 ] ], coming(saved.last).map { [ _1.kind, _1.audience, _1.capacity ] }.uniq, "Client chooses starts undecided"
    assert_equal [ [ "group", "women", 3 ] ], coming(saved.second).map { [ _1.kind, _1.audience, _1.capacity ] }.uniq
  end

  test "the answer says setId and setPlace; a time with one session has neither" do
    result = save(groups: [ ask_set(three), ask_group(at: "19:00", to: "20:00") ])
    json = result.times.map { ProviderApp::AvailabilityRuleJson.call(_1, sport_keys: result.sport_keys) }
    in_set, alone = json.partition { _1[:setId] }
    assert_equal [ 1, 2, 3 ], in_set.map { _1[:setPlace] }.sort
    assert_equal 1, in_set.map { _1[:setId] }.uniq.size
    assert_equal [ [ nil, nil ] ], alone.map { [ _1[:setId], _1[:setPlace] ] }
  end

  test "a fourth session added later joins the set, as set_place 4" do
    save(groups: [ ask_set(three) ])
    before = rows
    sessions = before.zip(three).map { |row, sent| sent.merge(ruleIds: [ row.id ]) } << one(audiences: %w[men], size: 5)
    save(groups: [ ask_set(sessions, set_id: before.first.set_id) ])
    after = rows
    assert_equal 4, after.size
    assert_equal [ before.first.set_id ], after.map(&:set_id).uniq
    assert_equal [ 1, 2, 3, 4 ], after.map(&:set_place)
    assert_equal before.map(&:id), after.first(3).map(&:id), "the first three are the same weekly times"
    assert_equal [ %w[men], 5 ], [ after.last.audiences, after.last.group_size ]
    assert_equal 8, coming(after.last).size
  end

  test "a session removed while it has bookings: its booked session stays, the set keeps the others in order" do
    save(groups: [ ask_set(three) ])
    first, second, third = rows
    second_sessions = coming(second).map(&:id)
    booked = coming(second).first
    book(booked)
    sent = [ three[0].merge(ruleIds: [ first.id ]), three[2].merge(ruleIds: [ third.id ]) ]
    save(groups: [ ask_set(sent, set_id: first.set_id) ])
    assert_equal [ first.id, third.id ], set_rows.map(&:id)
    assert_equal [ 1, 2 ], set_rows.map(&:set_place)
    booked.reload
    assert_equal [ "open", 1, "group", "women" ], [ booked.status, booked.booked_count, booked.kind, booked.audience ]
    assert_equal "booked", Booking.find_by!(slot_id: booked.id).status
    assert_equal [ booked.id ], SessionSlot.where(id: second_sessions, status: "open").pluck(:id), "its empty sessions go, as for any removed weekly time"
  end

  # ---- Refusals

  test "a time alone at Sunday 5:00 pm, then a set at the same start at that branch: 409 start taken" do
    save(groups: [ ask_group(at: "17:00", to: "18:00") ])
    refused(409, "start taken") { save(groups: [ ask_set(three) ]) }
    assert_equal 1, rows.size
  end

  test "a set at 5:00 pm, then a second time at 5:00 pm not in the set: 409 start taken; 5:30 pm is allowed (S-Q3)" do
    save(groups: [ ask_set(three) ])
    refused(409, "start taken") { save(groups: [ ask_group(at: "17:00", to: "18:00", coach: @owner) ]) }
    assert_equal 3, rows.size
    save(groups: [ ask_group(at: "17:30", to: "18:30", coach: @owner) ])
    assert_equal 4, rows.size
  end

  test "one coach in two sessions of the set: 409 coach twice, naming the second session" do
    sessions = [ one(coach: @sara), one(coach: @omar), one(coach: @omar, audiences: %w[women]) ]
    error = refused(409, "coach twice") { save(groups: [ ask_set(sessions) ]) }
    assert_equal 2, error.extra.dig(:details, :sessionIndex)
    assert_empty rows
  end

  test "a private coach (trainer) sending sessions: 400" do
    make_place(kind: "trainer")
    refused(400, "validation failed") { save(groups: [ ask_set([ one(coach: @owner), one ]) ]) }
    assert_empty rows
  end

  test "fewer than 2 or more than 20 sessions: 400" do
    refused(400, "validation failed") { save(groups: [ ask_set([ one(coach: @sara) ]) ]) }
    refused(400, "validation failed") { save(groups: [ ask_set([ one(coach: @sara), *Array.new(20) { one } ]) ]) }
    assert_empty rows
  end

  # ---- Per academy (A4)

  test "per academy with 2 branches: a set of 3 is 6 weekly times, one set of three at each branch" do
    @provider.update_columns(schedule_by: "academy")
    input = ProviderApp::WeeklyTimesInputValidator.call!(
      ActionController::Parameters.new(scope: "academy", groups: [ ask_set([ one, one(audiences: %w[women]), one(audiences: %w[men]) ], branch: nil) ]).permit!,
      schedule_by: "academy"
    )
    ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: Provider.find(@provider.id), user: @owner, input: input)
    saved = rows
    assert_equal 6, saved.size
    sets = saved.group_by { [ _1.branch_id, _1.set_id ] }
    assert_equal 2, sets.size
    assert_equal [ @main.id, @zayed.id ].sort, sets.keys.map(&:first).sort
    sets.each_value do |set|
      assert_equal [ 1, 2, 3 ], set.map(&:set_place)
      assert_equal [ %w[mixed], %w[women], %w[men] ], set.map(&:audiences)
    end
    copies = saved.group_by(&:timetable_id)
    assert_equal 3, copies.size, "each session is one academy-wide time, copied to every branch"
    assert_equal [ 2 ], copies.values.map(&:size).uniq
    assert_equal [ 1 ], copies.values.map { _1.map(&:set_place).uniq.size }.uniq
    saved.each { assert_equal 8, coming(_1).size }
  end

  # ---- Trips

  test "as many trips for a set of 2 as for a set of 20" do
    two = trips { save(groups: [ ask_set([ one(coach: @sara), one ]) ]) }.size
    AvailabilityRule.where(provider_id: @provider.id).find_each { SessionSlot.where(rule_id: _1.id).delete_all; _1.delete }
    twenty = trips { save(groups: [ ask_set([ one(coach: @sara), *Array.new(19) { one } ]) ]) }.size
    assert_equal two, twenty
    assert_equal 20, rows.size
  end
end
