require "test_helper"
require "support/weekly_times"

class ProviderApp::SaveWeeklyTimesOrchestratorTest < ActiveSupport::TestCase
  include WeeklyTimes

  setup do
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
  end

  # What the route sends after login (2 more).
  def saving(**sent)
    input = read_input(**sent)
    trips { ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: @provider, user: @owner, input: input) }.size
  end

  # Sets: the reads are two (the "same start" check is one more read, S-Q2, approved 2026-12-24).
  test "a new group: the two reads, the weekly times, their sessions, and the transaction's two" do
    assert_equal 6, saving(groups: [ ask_group([ 0 ]) ])
  end

  test "as many trips for one weekly time as for a hundred" do
    one = saving(groups: [ ask_group([ 0 ], at: "07:00", to: "08:00") ])
    assert_equal one, saving(groups: Array.new(14) { |i| ask_group((0..6).to_a, at: format("%02d:00", 9 + i), to: format("%02d:30", 9 + i)) })
    assert_equal 99, AvailabilityRule.where(provider: @provider).count
  end

  test "a sport comes as a key, is saved as its id with its sessions, and the answer says the key" do
    @sara.sport_ids = [ sport_id("swimming"), sport_id("padel") ]
    result = ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: @provider, user: @owner, input: read_input(groups: [ ask_group([ 0 ], sport: "padel") ]))
    saved = AvailabilityRule.find_by!(provider: @provider, coach: @sara)
    assert_equal sport_id("padel"), saved.sport_id
    assert_equal [ sport_id("padel") ], coming(saved).map(&:sport_id).uniq
    json = assert_no_trips { ProviderApp::WeeklyTimesResponseDto.new(result).as_json }
    assert_equal [ "padel" ], json[:rules].map { _1[:sport] }
  end

  test "a sport in the private week's ranges too, with no query to turn keys into ids" do
    @sara.sport_ids = [ sport_id("padel") ] # her one sport: saving with no sport sent is the same save
    with = saving(week: ask_week({ 0 => %w[17:00 18:00] }, sport: "padel"), groups: [ ask_group([ 1 ], sport: "padel") ])
    AvailabilityRule.where(provider: @provider).delete_all
    SessionSlot.where(provider: @provider).delete_all
    assert_equal saving(week: ask_week({ 0 => %w[17:00 18:00] }), groups: [ ask_group([ 1 ]) ]), with
    AvailabilityRule.where(provider: @provider).delete_all
    SessionSlot.where(provider: @provider).delete_all
    save(week: ask_week({ 0 => %w[17:00 18:00] }, sport: "padel"))
    assert_equal [ sport_id("padel") ], AvailabilityRule.where(provider: @provider, coach: @sara).pluck(:sport_id)
  end

  test "an unknown sport is a 400, never an empty sport" do
    [ { groups: [ ask_group([ 0 ], sport: "chess") ] }, { week: ask_week({ 0 => %w[17:00 18:00] }, sport: "chess") }, { groups: [ ask_group([ 0 ], sport: 5) ] } ].each do |sent|
      error = assert_raises(ApiError) { save(**sent) }
      assert_equal [ 400, "validation failed", :sport ], [ error.status, error.message, error.field ]
    end
  end

  test "a sport the coach doesn't teach is a 400" do
    assert_refused(400, "sport not taught") { save(groups: [ ask_group([ 0 ], sport: "padel") ]) }
  end

  test "nothing changed: only the two reads" do
    group = weekly_with_sessions
    assert_equal 2, saving(groups: [ ask_group(of: [ group ]) ])
  end

  # 13 with the sets read (the "same start" check, S-Q2, approved 2026-12-24).
  test "the biggest save there is is 13 trips at most" do
    save(week: ask_week((0..6).to_h { [ _1, %w[06:00 12:00] ] }))
    groups = Array.new(20) { |i| ask_group((0..6).to_a, at: format("%02d:%02d", 13 + (i / 2), (i % 2) * 30), to: format("%02d:%02d", 13 + (i / 2), ((i % 2) * 30) + 29)) }
    save(groups: groups.first(10))
    old = AvailabilityRule.where(provider: @provider, kind: "group").group_by(&:start_time).values
    book(SessionSlot.where(provider: @provider).order(:starts_at).last)
    # One start per time (sets plan, owner 2026-12-24): each old group moves to a start of its own.
    moved = old.each_with_index.map { |rows, i| ask_group([ 0, 3 ], of: rows, at: format("%02d:%02d", 7 + (i / 2), (i % 2) * 30), to: format("%02d:%02d", 7 + (i / 2), ((i % 2) * 30) + 29)) }
    count = saving(week: ask_week((0..6).to_h { [ _1, %w[06:30 12:30] ] }, minutes: 30), groups: moved + groups.last(10))
    assert_operator count, :<=, 13
  end

  test "the answer has this coach's times here, and what the coach should know" do
    weekly(coach: @omar, at: "17:30", to: "18:30") # one start per time: Omar's starts half an hour later
    elsewhere = weekly_with_sessions(branch: @zayed, kind: "private")
    book(coming(elsewhere).first)
    result = save(groups: [ ask_group ])
    assert_equal [ [ "group", @sara.id ] ], result.times.map { [ _1.kind, _1.coach_id ] }
    assert_equal [ 0, 1, 1 ], [ result.kept_booked, result.closed_private, result.booked_private ]
    assert_not elsewhere.reload.published
  end

  # The write is refused `times` times because somebody changed a row between the read and the save.
  def interrupted(times, error = ProviderApp::WeeklyTimesWriter::Changed)
    real = ProviderApp::WeeklyTimesWriter.method(:save!)
    refused = 0
    swap_method(ProviderApp::WeeklyTimesWriter, :save!, ->(rows) { (refused += 1) <= times ? raise(error) : real.call(rows) }) { yield }
  end

  test "when something changed meanwhile it reads again, three times at most" do
    [ ProviderApp::WeeklyTimesWriter::Changed, ActiveRecord::Deadlocked, ActiveRecord::SerializationFailure ].each_with_index do |error, i|
      interrupted(2, error) { assert_equal i + 1, save(groups: [ ask_group([ i ]) ]).times.size }
    end
    interrupted(3) { assert_refused(409, "schedule changed, try again") { save(groups: [ ask_group([ 5 ]) ]) } }
    assert_equal 3, AvailabilityRule.where(provider: @provider).count
  end

  test "a second try knows what the place offers now" do
    real, tries = ProviderApp::WeeklyTimesWriter.method(:save!), 0
    change = lambda do |rows|
      next real.call(rows) if (tries += 1) > 1

      Provider.find(@provider.id).update!(audiences: %w[women kids])
      raise ProviderApp::WeeklyTimesWriter::Changed
    end
    swap_method(ProviderApp::WeeklyTimesWriter, :save!, change) { assert_refused(400, "audience not offered") { save(groups: [ ask_group ]) } }
  end

  test "a refusal leaves everything as it was" do
    assert_no_difference -> { AvailabilityRule.count } do
      assert_refused(409, "coach not at this branch") { save(week: ask_week({ 1 => %w[10:00 12:00] }, coach: @omar)) }
    end
  end

  # ---- D1: women-only pool (whole_place) and covered pool, per weekly time

  # Read afresh: the writer saves with plain SQL, which leaves the query cache as it was.
  def saved_group = AvailabilityRule.uncached { AvailabilityRule.find_by!(provider: @provider, coach: @sara, kind: "group") }
  def facts(rule) = [ rule.audience, rule.whole_place, rule.covered ]

  test "a women-only pool: the weekly time and its sessions say so" do
    save(groups: [ ask_group([ 0 ], audience: "women", wholePlace: true) ])
    assert_equal [ "women", true, false ], facts(saved_group)
    assert_operator coming(saved_group).size, :>, 0
    assert_equal [ [ "women", true, false ] ], coming(saved_group).map { facts(_1) }.uniq
  end

  test "a women-only group, or a time that doesn't say, is saved as today: no whole place, not covered" do
    save(groups: [ ask_group([ 0 ], audience: "women") ])
    assert_equal [ "women", false, false ], facts(saved_group)
    assert_equal [ [ "women", false, false ] ], coming(saved_group).map { facts(_1) }.uniq
  end

  test "a whole place for anyone but women is a 400" do
    %w[mixed men kids].each do |audience|
      error = assert_raises(ApiError) { save(groups: [ ask_group([ 0 ], audience: audience, wholePlace: true) ]) }
      assert_equal [ 400, "Only a women-only session can be women-only pool." ], [ error.status, error.message ]
    end
    error = assert_raises(ApiError) { save(week: ask_week({ 0 => %w[17:00 18:00] }, audience: "men", wholePlace: true)) }
    assert_equal 400, error.status
    error = assert_raises(ApiError) { save(groups: [ ask_group([ 0 ], audience: "women", wholePlace: "yes") ]) }
    assert_equal [ 400, :whole_place ], [ error.status, error.field ]
  end

  test "changing the audience to men clears the whole place, on the time and its sessions" do
    save(groups: [ ask_group([ 0 ], audience: "women", wholePlace: true) ])
    save(groups: [ ask_group([ 0 ], of: [ saved_group ], audience: "men") ])
    assert_equal [ "men", false, false ], facts(saved_group)
    assert_equal [ [ "men", false, false ] ], coming(saved_group).map { facts(_1) }.uniq
  end

  test "a booked women-only group made a women-only pool: the booked session follows" do
    save(groups: [ ask_group([ 0 ], audience: "women") ])
    booked = coming(saved_group).first
    book(booked)
    save(groups: [ ask_group([ 0 ], of: [ saved_group ], audience: "women", wholePlace: true) ])
    assert_equal [ "women", true, false ], facts(booked.reload)
  end

  test "a time changed from women to men: a booked women session keeps its women-only pool" do
    save(groups: [ ask_group([ 0 ], audience: "women", wholePlace: true) ])
    booked = coming(saved_group).first
    book(booked)
    save(groups: [ ask_group([ 0 ], of: [ saved_group ], audience: "men") ])
    assert_equal [ "men", false, false ], facts(saved_group)
    assert_equal [ "women", true, false ], facts(booked.reload)
  end

  test "a private week's range can be a women-only pool and covered" do
    save(week: ask_week({ 0 => %w[17:00 18:00] }, audience: "women", wholePlace: true, covered: true))
    time = AvailabilityRule.find_by!(provider: @provider, coach: @sara, kind: "private")
    assert_equal [ "women", true, true ], facts(time)
    assert_equal [ [ "women", true, true ] ], coming(time).map { facts(_1) }.uniq
    save(week: ask_week({ 0 => %w[17:00 18:00] }, audience: "women"))
    assert_equal [ "women", false, false ], facts(time.reload)
    assert_equal [ [ "women", false, false ] ], coming(time).map { facts(_1) }.uniq
  end

  test "a covered swimming time: saved, and on its sessions" do
    save(groups: [ ask_group([ 0 ], covered: true) ])
    assert_equal [ "mixed", false, true ], facts(saved_group)
    assert_equal [ [ "mixed", false, true ] ], coming(saved_group).map { facts(_1) }.uniq
  end

  # Sets plan (owner 2026-12-24, a place may have two pools): two at one start are one time with two sessions, each its own pool.
  test "a time at 11:00 with two sessions, one covered and one open, is two weekly times of one set" do
    pool = ->(covered, coach) { { ruleIds: [], coachId: coach, kinds: %w[group], audiences: %w[mixed], groupSize: 8, memberSeats: 0, covered: covered } }
    save(groups: [ { ruleIds: [], branchId: @main.id, weekdays: [ 0 ], startTime: "11:00", endTime: "12:00", sessions: [ pool.(true, @sara.id), pool.(false, nil) ] } ])
    saved = AvailabilityRule.where(provider: @provider, kind: "group").order(:set_place)
    assert_equal [ true, false ], saved.map(&:covered)
    assert_equal 1, saved.map(&:set_id).uniq.size
    assert_refused(409, "start taken") { save(groups: [ ask_group([ 0 ], at: "11:00", to: "12:00") ]) }
  end

  test "covered on a sport that isn't swimming is a 400" do
    @sara.sport_ids = [ sport_id("swimming"), sport_id("padel") ]
    error = assert_raises(ApiError) { save(groups: [ ask_group([ 0 ], sport: "padel", covered: true) ]) }
    assert_equal [ 400, "Covered pool is for swimming times." ], [ error.status, error.message ]
    error = assert_raises(ApiError) { save(groups: [ ask_group([ 0 ], covered: 1) ]) }
    assert_equal [ 400, :covered ], [ error.status, error.field ]
  end

  test "a swimming time changed to padel is no longer covered, nor are its sessions" do
    @sara.sport_ids = [ sport_id("swimming"), sport_id("padel") ]
    save(groups: [ ask_group([ 0 ], sport: "swimming", covered: true) ])
    save(groups: [ ask_group([ 0 ], of: [ saved_group ], sport: "padel") ])
    assert_equal [ sport_id("padel"), false ], [ saved_group.sport_id, saved_group.covered ]
    assert_equal [ false ], coming(saved_group).map(&:covered).uniq
  end

  test "the answer says wholePlace and covered" do
    result = save(groups: [ ask_group([ 0 ], audience: "women", wholePlace: true, covered: true) ])
    json = ProviderApp::WeeklyTimesResponseDto.new(result).as_json
    assert_equal [ [ true, true ] ], json[:rules].map { _1.values_at(:wholePlace, :covered) }
  end

  test "the branch pool card no longer takes covered or women only" do
    %w[covered women_only].each do |gone|
      error = assert_raises(ApiError) { ProviderApp::BranchParams.parse(ActionController::Parameters.new(poolFeatures: [ "heated", gone ]), require_name: false) }
      assert_equal 400, error.status
    end
    assert_equal %w[heated], ProviderApp::BranchParams.parse(ActionController::Parameters.new(poolFeatures: [ "heated" ]), require_name: false)[:pool_features]
  end
end
