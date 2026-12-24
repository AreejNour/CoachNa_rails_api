require "test_helper"
require "support/weekly_times"

# A4 Task 5: an academy timetabled per academy enters each time once; it is saved as one linked copy per active branch
# (availability_rules.timetable_id, decision A4-Q1), and every edit or delete changes all copies in one save.
class ProviderApp::SaveAcademyTimesOrchestratorTest < ActiveSupport::TestCase
  include WeeklyTimes

  setup do
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
    @provider.update_columns(schedule_by: "academy")
  end

  def read_input(**) = ProviderApp::WeeklyTimesInputValidator.call!(ActionController::Parameters.new(scope: "academy", **).permit!, schedule_by: "academy")
  def wide_group(weekdays = [ 0 ], at: "10:00", to: "11:00", of: [], **) = { ruleIds: of.map { _1.respond_to?(:id) ? _1.id : _1 }, weekdays: weekdays, startTime: at, endTime: to,
                                                                            audience: "mixed", seats: 6, memberSeats: 0, sport: "swimming", ** }
  def save_wide(**) = ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: Provider.find(@provider.id), user: @owner, input: read_input(**))
  # Read past the query cache: the writer's statements don't clear it.
  def copies = AvailabilityRule.uncached { AvailabilityRule.where(provider: @provider).order(:branch_id).to_a }
  def free_seats(rule) = coming(rule).first.then { _1.capacity - _1.booked_count }

  test "Sun 10:00-11:00 swimming, 6 seats: one copy at each branch, one timetable, each with its own 8 weeks of sessions" do
    save_wide(groups: [ wide_group ])
    main, zayed = copies.partition { _1.branch_id == @main.id }.map(&:sole)
    assert_not_nil main.timetable_id
    assert_equal main.timetable_id, zayed.timetable_id
    [ main, zayed ].each do |copy|
      assert_equal [ nil, 6, "group", 0, "10:00" ], [ copy.coach_id, copy.capacity, copy.kind, copy.weekday, copy.start_time.strftime("%H:%M") ]
      assert_equal 8, coming(copy).size
      assert_equal [ copy.branch_id ], coming(copy).map(&:branch_id).uniq
      assert_equal [ nil ], coming(copy).map(&:coach_id).uniq
    end
  end

  test "a booking at Main is a Main session: Zayed still has 6 free seats" do
    save_wide(groups: [ wide_group ])
    main, zayed = copies.partition { _1.branch_id == @main.id }.map(&:sole)
    book(coming(main).first)
    assert_equal 5, free_seats(main)
    assert_equal 6, free_seats(zayed)
    assert_empty coming(main).map(&:id) & coming(zayed).map(&:id)
  end

  test "editing the time changes every copy; a booked session stays at its hour, as for any weekly time" do
    save_wide(groups: [ wide_group ])
    main, zayed = copies.partition { _1.branch_id == @main.id }.map(&:sole)
    booked = coming(zayed).first
    book(booked)
    result = save_wide(groups: [ wide_group(at: "11:00", to: "12:00", of: [ main ]) ])
    assert_equal [ "11:00" ], copies.map { _1.start_time.strftime("%H:%M") }.uniq
    assert_equal [ main.timetable_id ], copies.map(&:timetable_id).uniq
    assert_equal 2, copies.size
    assert_equal 10, booked.reload.starts_at.in_time_zone(ZONE).hour
    assert_equal "open", booked.status
    assert_equal 1, result.kept_booked
    assert_equal [ 11 ], coming(main).map { _1.starts_at.in_time_zone(ZONE).hour }.uniq
  end

  test "the time can be named by any of its copies" do
    save_wide(groups: [ wide_group ])
    zayed = copies.find { _1.branch_id == @zayed.id }
    save_wide(groups: [ wide_group(seats: 9, of: [ zayed ]) ])
    assert_equal [ 9 ], copies.map(&:capacity).uniq
  end

  test "deleting the time deletes every copy" do
    save_wide(groups: [ wide_group ])
    save_wide(groups: [ wide_group([], of: [ copies.first ]) ])
    assert_empty copies
    assert_equal 0, SessionSlot.where(provider: @provider).upcoming.open.count
  end

  test "a hidden branch gets no copy" do
    @zayed.update!(status: "hidden")
    save_wide(groups: [ wide_group ])
    assert_equal [ @main.id ], copies.map(&:branch_id)
  end

  test "a private week, academy-wide: each hour at every branch" do
    save_wide(week: { sessionMinutes: 60, audience: "mixed", busy: [], days: [ { weekday: 1, ranges: [ { start: "09:00", end: "11:00", sport: "swimming" } ] } ] })
    assert_equal 4, copies.size
    assert_equal 2, copies.map(&:timetable_id).uniq.size
    assert_equal [ "private" ], copies.map(&:kind).uniq
    assert_equal [ 60 ], Branch.where(provider: @provider).pluck(:session_minutes).uniq
  end

  test "a copy changed since it was read: read again and saved" do
    save_wide(groups: [ wide_group ])
    main = copies.first
    calls = 0
    load = ProviderApp::WeeklyTimesContext.method(:load_academy)
    stale = lambda do |**args|
      loaded = load.call(**args)
      AvailabilityRule.where(id: main.id).update_all(note: "changed meanwhile") if (calls += 1) == 1
      loaded
    end
    swap_method(ProviderApp::WeeklyTimesContext, :load_academy, stale) { save_wide(groups: [ wide_group(seats: 7, of: [ main ]) ]) }
    assert_equal 2, calls
    assert_equal [ 7 ], copies.map(&:capacity).uniq
  end

  test "a branch opened while we save: read again, and the new branch gets the time too" do
    calls = 0
    load = ProviderApp::WeeklyTimesContext.method(:load_academy)
    late = lambda do |**args|
      loaded = load.call(**args)
      @late = Branch.create!(provider: @provider, name: "Late", status: "active", session_minutes: 60) if (calls += 1) == 1
      loaded
    end
    swap_method(ProviderApp::WeeklyTimesContext, :load_academy, late) { save_wide(groups: [ wide_group ]) }
    assert_equal 2, calls
    assert_equal [ @main.id, @zayed.id, @late.id ].sort, copies.map(&:branch_id).sort
  end

  test "changed every time: 409 after three tries" do
    always = ->(*) { raise ProviderApp::WeeklyTimesWriter::Changed }
    error = swap_method(ProviderApp::WeeklyTimesWriter, :save!, always) { assert_raises(ApiError) { save_wide(groups: [ wide_group ]) } }
    assert_equal [ 409, "schedule changed, try again" ], [ error.status, error.message ]
  end

  test "as many trips for 2 branches as for 20" do
    trips_for = lambda do
      AvailabilityRule.where(provider: @provider).delete_all
      SessionSlot.where(provider: @provider).delete_all
      input = read_input(groups: [ wide_group ])
      trips { ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: Provider.find(@provider.id), user: @owner, input: input) }.size
    end
    two = trips_for.call
    18.times { Branch.create!(provider: @provider, name: "B#{_1}", status: "active", session_minutes: 60) }
    assert_equal two, trips_for.call
    assert_equal 20, copies.size
  end

  test "the academy-wide save needs the academy-wide scope, no branch and no coach" do
    error = assert_raises(ApiError) { ProviderApp::WeeklyTimesInputValidator.call!(params(groups: [ ask_group(coach: nil) ]), schedule_by: "academy") }
    assert_equal 400, error.status
    error = assert_raises(ApiError) { read_input(groups: [ wide_group(branchId: @main.id) ]) }
    assert_equal 400, error.status
    # Sets plan, S-Q4 (owner 2026-12-24): a time may have its own coach per academy too.
    assert_equal @sara.id, read_input(groups: [ wide_group(coachId: @sara.id) ]).groups.sole.coach_id
    error = assert_raises(ApiError) { ProviderApp::WeeklyTimesInputValidator.call!(ActionController::Parameters.new(scope: "academy", groups: [ wide_group ]).permit!) }
    assert_equal 400, error.status
  end

  test "an academy coach can't save the academy-wide timetable" do
    error = assert_raises(ApiError) { ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: Provider.find(@provider.id), user: @sara, input: read_input(groups: [ wide_group ])) }
    assert_equal 403, error.status
  end

  test "A4 review: the session length of an academy-wide private week is every open branch's" do
    save_wide(week: { sessionMinutes: 45, audience: "mixed", busy: [], days: [ { weekday: 1, ranges: [ { start: "09:00", end: "10:30", sport: "swimming" } ] } ] })
    assert_equal [ 45 ], Branch.where(provider: @provider).pluck(:session_minutes).uniq
  end
end

# GET /provider/availability?scope=academy: one row per academy-wide time, with how many branches have it.
class ProviderApp::AcademyTimesListTest < ActionDispatch::IntegrationTest
  include WeeklyTimes

  setup do
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
    @provider.update_columns(schedule_by: "academy")
    input = ProviderApp::WeeklyTimesInputValidator.call!(ActionController::Parameters.new(scope: "academy", groups: [
      { ruleIds: [], weekdays: [ 0, 2 ], startTime: "10:00", endTime: "11:00", audience: "mixed", seats: 6, memberSeats: 0, sport: "swimming" }
    ]).permit!, schedule_by: "academy")
    ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: Provider.find(@provider.id), user: @owner, input: input)
  end

  test "one row per timetable, with timetableId and branches" do
    get "/provider/availability", params: { scope: "academy" }, headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
    assert_response :success
    rows = response.parsed_body.dig("data", "rules")
    assert_equal 2, rows.size
    assert_equal [ 2 ], rows.map { _1["branches"] }.uniq
    assert_equal AvailabilityRule.where(provider: @provider).distinct.pluck(:timetable_id).sort, rows.map { _1["timetableId"] }.sort
    assert_equal rows.map { _1["id"] }.sort, rows.map { _1["id"] }.uniq.sort
    assert(rows.all? { AvailabilityRule.exists?(_1["id"]) })
  end

  test "without the scope: every copy, each saying its timetable" do
    get "/provider/availability", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
    rows = response.parsed_body.dig("data", "rules")
    assert_equal 4, rows.size
    assert(rows.all? { _1["timetableId"] })
  end
end
