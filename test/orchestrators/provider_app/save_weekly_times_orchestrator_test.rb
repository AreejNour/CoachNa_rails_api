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

  test "a new group: the read, the weekly times, their sessions, and the transaction's two" do
    assert_equal 5, saving(groups: [ ask_group([ 0 ]) ])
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

  test "nothing changed: only the read" do
    group = weekly_with_sessions
    assert_equal 1, saving(groups: [ ask_group(of: [ group ]) ])
  end

  test "the biggest save there is is 12 trips at most" do
    save(week: ask_week((0..6).to_h { [ _1, %w[06:00 12:00] ] }))
    groups = Array.new(20) { |i| ask_group((0..6).to_a, at: format("%02d:%02d", 13 + (i / 2), (i % 2) * 30), to: format("%02d:%02d", 13 + (i / 2), ((i % 2) * 30) + 29)) }
    save(groups: groups.first(10))
    old = AvailabilityRule.where(provider: @provider, kind: "group").group_by(&:start_time).values
    book(SessionSlot.where(provider: @provider).order(:starts_at).last)
    count = saving(week: ask_week((0..6).to_h { [ _1, %w[06:30 12:30] ] }, minutes: 30), groups: old.map { ask_group([ 0, 3 ], of: _1, at: "12:30", to: "13:00") } + groups.last(10))
    assert_operator count, :<=, 12
  end

  test "the answer has this coach's times here, and what the coach should know" do
    weekly(coach: @omar)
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
end
