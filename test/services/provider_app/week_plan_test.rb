require "test_helper"

class ProviderApp::WeekPlanTest < ActiveSupport::TestCase
  Rule = Struct.new(:weekday, :start_time, :end_time, :published)

  setup do
    admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    @provider = Admin::ProviderCreation.call(admin: admin, params: {
      kind: "trainer", name: "Hana", owner_name: "Hana", phone: "1000000001", country: "EG", sports: [ "padel" ],
      branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }, commission: "15", owner_sports: [ "yoga" ]
    })
    @branch = @provider.branches.sole
  end

  def params(overrides = {})
    ActionController::Parameters.new({
      branchId: @branch.id, coachId: nil, sessionMinutes: 60, audience: "mixed",
      days: [ { weekday: 0, ranges: [ { start: "17:00", end: "21:00" } ] } ], busy: []
    }.merge(overrides))
  end

  def parse(overrides = {})
    ProviderApp::WeekPlan.parse(params(overrides), provider: @provider)
  end

  def assert_invalid(field, overrides)
    error = assert_raises(ApiError) { parse(overrides) }
    assert_equal field, error.field
  end

  def day(*ranges, weekday: 0)
    { weekday: weekday, ranges: ranges.map { |s, e| { start: s, end: e } } }
  end

  def rule(weekday, start_time, end_time, published: true)
    t = ->(s) { Time.utc(2000, 1, 1, *s.split(":").map(&:to_i)) }
    Rule.new(weekday, t.(start_time), t.(end_time), published)
  end

  test "pieces split a range into whole sessions" do
    assert_equal [ [ 0, 1020, 1080 ], [ 0, 1080, 1140 ], [ 0, 1140, 1200 ], [ 0, 1200, 1260 ] ],
                 ProviderApp::WeekPlan.pieces({ 0 => [ [ 1020, 1260 ] ] }, 60)
  end

  test "pieces drop a remainder shorter than a session" do
    assert_equal [ [ 0, 1020, 1110 ], [ 0, 1110, 1200 ] ],
                 ProviderApp::WeekPlan.pieces({ 0 => [ [ 1020, 1260 ] ] }, 90)
  end

  test "pieces are sorted across days and ranges" do
    result = ProviderApp::WeekPlan.pieces({ 2 => [ [ 600, 660 ] ], 0 => [ [ 900, 960 ], [ 540, 600 ] ] }, 60)
    assert_equal [ [ 0, 540, 600 ], [ 0, 900, 960 ], [ 2, 600, 660 ] ], result
  end

  test "parse returns the plan with minutes of day" do
    plan = parse(days: [ day([ "09:00", "12:00" ], [ "12:00", "13:00" ]) ], busy: [ { weekday: 0, start: "10:00" } ])
    assert_equal @branch, plan[:branch]
    assert_nil plan[:coach_id]
    assert_equal 60, plan[:session_minutes]
    assert_equal "mixed", plan[:audience]
    assert_equal({ 0 => [ [ 540, 720 ], [ 720, 780 ] ] }, plan[:days])
    assert_equal Set[[ 0, 600 ]], plan[:busy]
  end

  test "parse ignores busy entries that match no piece" do
    plan = parse(busy: [ { weekday: 3, start: "08:00" } ])
    assert_equal Set[[ 3, 480 ]], plan[:busy]
  end

  test "parse rejects overlapping ranges in a day" do
    assert_invalid :ranges, days: [ day([ "17:00", "19:00" ], [ "18:30", "21:00" ]) ]
  end

  test "parse rejects bad ranges" do
    assert_invalid :ranges, days: [ day([ "17:00", "17:00" ]) ]
    assert_invalid :ranges, days: [ day([ "18:00", "17:00" ]) ]
    assert_invalid :ranges, days: [ day([ "17:10", "18:00" ]) ]
    assert_invalid :ranges, days: [ day([ "17:00", "99:00" ]) ]
    assert_invalid :ranges, days: [ day([ "06:00", "07:00" ], [ "08:00", "09:00" ], [ "10:00", "11:00" ], [ "12:00", "13:00" ], [ "14:00", "15:00" ]) ]
    assert_invalid :ranges, days: [ { weekday: 0, ranges: [] } ]
  end

  test "parse rejects bad days" do
    assert_invalid :days, days: [ day([ "09:00", "10:00" ]), day([ "11:00", "12:00" ]) ]
    assert_invalid :days, days: "x"
    assert_invalid :weekday, days: [ day([ "09:00", "10:00" ], weekday: 7) ]
  end

  test "parse rejects bad session minutes and audience" do
    assert_invalid :session_minutes, sessionMinutes: 50
    assert_invalid :audience, audience: "teens"
    assert_invalid :audience, audience: nil
  end

  test "parse accepts every rule audience including kids" do
    AvailabilityRule::AUDIENCES.each { |a| assert_equal a, parse(audience: a)[:audience] }
  end

  test "parse rejects malformed busy entries" do
    assert_invalid :busy, busy: [ { weekday: 9, start: "10:00" } ]
    assert_invalid :busy, busy: [ { weekday: 0, start: "10:10" } ]
    assert_invalid :busy, busy: [ { weekday: 0 } ]
    assert_invalid :busy, busy: "x"
  end

  test "parse 404s for another provider's branch and an unknown coach" do
    assert_equal 404, assert_raises(ApiError) { parse(branchId: SecureRandom.uuid) }.status
    assert_equal 404, assert_raises(ApiError) { parse(coachId: SecureRandom.uuid) }.status
  end

  test "diff keeps a matching rule and creates nothing" do
    existing = rule(0, "17:00", "18:00")
    result = ProviderApp::WeekPlan.diff([ existing ], [ [ 0, 1020, 1080 ] ], busy: Set.new, clashes: [])
    assert_equal [ [ existing, true ] ], result[:keep]
    assert_empty result[:create]
    assert_empty result[:destroy]
  end

  test "diff replaces a legacy long rule with pieces" do
    legacy = rule(0, "17:00", "21:00")
    pieces = ProviderApp::WeekPlan.pieces({ 0 => [ [ 1020, 1260 ] ] }, 60)
    result = ProviderApp::WeekPlan.diff([ legacy ], pieces, busy: Set.new, clashes: [])
    assert_equal [ legacy ], result[:destroy]
    assert_equal 4, result[:create].size
    assert_empty result[:keep]
  end

  test "diff destroys a rule whose piece is gone and duplicates of a kept piece" do
    a = rule(0, "17:00", "18:00")
    dup = rule(0, "17:00", "18:00")
    gone = rule(1, "10:00", "11:00")
    result = ProviderApp::WeekPlan.diff([ a, dup, gone ], [ [ 0, 1020, 1080 ] ], busy: Set.new, clashes: [])
    assert_equal [ [ a, true ] ], result[:keep]
    assert_equal [ dup, gone ], result[:destroy]
  end

  test "diff unpublishes busy pieces, kept or new" do
    existing = rule(0, "17:00", "18:00")
    pieces = [ [ 0, 1020, 1080 ], [ 0, 1080, 1140 ] ]
    result = ProviderApp::WeekPlan.diff([ existing ], pieces, busy: Set[[ 0, 1020 ], [ 0, 1080 ]], clashes: [])
    assert_equal [ [ existing, false ] ], result[:keep]
    assert_equal [ [ 0, 1080, 1140, false ] ], result[:create]
  end

  test "diff unpublishes a piece overlapping another branch but not one only touching it" do
    pieces = [ [ 0, 1020, 1080 ] ]
    overlap = ProviderApp::WeekPlan.diff([], pieces, busy: Set.new, clashes: [ [ 0, 1050, 1110 ] ])
    assert_equal [ [ 0, 1020, 1080, false ] ], overlap[:create]
    touching = ProviderApp::WeekPlan.diff([], pieces, busy: Set.new, clashes: [ [ 0, 1080, 1140 ] ])
    assert_equal [ [ 0, 1020, 1080, true ] ], touching[:create]
    other_day = ProviderApp::WeekPlan.diff([], pieces, busy: Set.new, clashes: [ [ 1, 1020, 1080 ] ])
    assert_equal [ [ 0, 1020, 1080, true ] ], other_day[:create]
  end
end
