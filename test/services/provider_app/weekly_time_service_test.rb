require "test_helper"
require "support/admin_weekly_times"

# The weekly times alone, with the academy's and the coach's answers passed in as the orchestrator does.
class ProviderApp::WeeklyTimeServiceTest < ActiveSupport::TestCase
  include AdminWeeklyTimes

  setup do
    freeze_time
    make_place
  end

  def plan(coach: @sara, **sent)
    input = read_input(**sent)
    week = load_week(coach: coach, times: input.time_ids)
    assert_no_trips do
      allowed = ProviderApp::AcademyService.new(week).allowed
      taken = ProviderApp::CoachService.new(week).hours_taken(without: input.deleted_time_ids)
      ProviderApp::WeeklyTimeService.new(week).plan(input, allowed: allowed, hours_taken: taken)
    end
  end

  def brief(times) = times.map { [ _1.weekday, _1.start_time.strftime("%H:%M"), _1.published ] }.sort
  def steps(plan) = plan.steps.map(&:first)

  test "a week is cut into whole sessions; matching hours stay, the others go" do
    stays, goes = weekly(kind: "private", at: "10:00", to: "11:00"), weekly(kind: "private", at: "14:00", to: "15:00")
    plan = plan(week: ask_week({ 0 => %w[10:00 12:30] }))
    assert_equal [ [ 0, "11:00", true ] ], brief(plan.added)
    assert_equal [ goes.id ], plan.deleted.map(&:id)
    assert_empty plan.changed
    assert_includes plan.all.map(&:id), stays.id
    assert_equal %i[deleted added week_saved], steps(plan)
  end

  test "an hour marked busy, or taken by a group or at another branch, is saved but not offered" do
    weekly(at: "11:00", to: "12:00")
    weekly(branch: @zayed, kind: "private", at: "12:30", to: "13:30")
    weekly(branch: @zayed, weekday: 1, at: "10:00", to: "11:00")
    weekly(branch: @zayed, at: "10:00", to: "11:00", published: false)
    plan = plan(week: ask_week({ 0 => %w[10:00 15:00] }, busy: [ { weekday: 0, start: "14:00" } ]))
    assert_equal [ [ 0, "10:00", true ], [ 0, "11:00", false ], [ 0, "12:00", false ], [ 0, "13:00", false ], [ 0, "14:00", false ] ], brief(plan.added)
  end

  test "a group being deleted gives its hour to private time sent with it" do
    group = weekly
    plan = plan(week: ask_week({ 0 => %w[17:00 18:00] }), groups: [ ask_group([], of: [ group ]) ])
    assert_equal [ [ 0, "17:00", true ] ], brief(plan.added)
    assert_equal [ group.id ], plan.deleted.map(&:id)
  end

  test "a kept hour stops and starts again" do
    time = weekly(kind: "private", at: "10:00", to: "11:00")
    stopped = plan(week: ask_week({ 0 => %w[10:00 11:00] }, busy: [ { weekday: 0, start: "10:00" } ]))
    assert_equal [ [ 0, "10:00", false ] ], brief(stopped.changed)
    assert_equal %i[stopped week_saved], steps(stopped)
    time.update!(published: false)
    assert_equal %i[started week_saved], steps(plan(week: ask_week({ 0 => %w[10:00 11:00] })))
  end

  test "an hour's type and sport: its range's, else the deleted time's it starts in, else the week's" do
    [ @provider, @sara ].each { give_sports(_1, "swimming", "tennis") }
    weekly(kind: "private", at: "10:00", to: "12:00", audience: "women", sport_id: sport_id("tennis"))
    plan = plan(week: ask_week({ 0 => %w[10:00 12:00] }, audience: "kids"))
    assert_equal [ [ "women", sport_id("tennis") ] ] * 2, plan.added.map { [ _1.audience, _1.sport_id ] }
    plan = plan(week: ask_week({ 1 => %w[10:00 11:00] }, audience: "kids", sport: "swimming"))
    assert_equal [ [ "kids", sport_id("swimming") ] ], plan.added.map { [ _1.audience, _1.sport_id ] }
    plan = plan(week: ask_week({ 0 => %w[10:00 11:00] }, audience: "kids").tap { _1[:days][0][:ranges][0].merge!(audience: "men", sport: "swimming") })
    assert_equal [ [ "men", sport_id("swimming") ] ], plan.added.map { [ _1.audience, _1.sport_id ] }
    assert_refused(400, "sport required") { plan(week: ask_week({ 1 => %w[10:00 11:00] })) }
  end

  test "a kept hour takes another type and sport when its range says one" do
    [ @provider, @sara ].each { give_sports(_1, "swimming", "tennis") }
    weekly(kind: "private", at: "10:00", to: "11:00", sport_id: sport_id("swimming"))
    same = plan(week: ask_week({ 0 => %w[10:00 11:00] }))
    assert_equal [ [], %i[week_saved] ], [ same.changed, steps(same) ]
    other = plan(week: ask_week({ 0 => %w[10:00 11:00] }).tap { _1[:days][0][:ranges][0].merge!(audience: "men", sport: "tennis") })
    assert_equal [ [ "men", sport_id("tennis") ] ], other.changed.map { [ _1.audience, _1.sport_id ] }
    assert_equal %i[given_other_type given_other_sport week_saved], steps(other)
  end

  test "the branch's session length, only when it changes" do
    assert_nil plan(week: ask_week).branch_minutes
    assert_equal 30, plan(week: ask_week(minutes: 30)).branch_minutes
    assert_nil plan(groups: [ ask_group ]).branch_minutes
  end

  test "a group: ticked days are changed or added, the others go" do
    sunday, monday = weekly(note: "Bring a towel"), weekly(weekday: 1)
    plan = plan(groups: [ ask_group([ 0, 2 ], of: [ sunday, monday ], seats: 10, memberSeats: 3, audience: "women") ])
    changed = plan.changed.sole
    assert_equal [ sunday.id, 7, 3, "women", "Bring a towel" ], [ changed.id, changed.capacity, changed.member_seats, changed.audience, changed.note ]
    assert_equal [ [ 2, "17:00", true ] ], brief(plan.added)
    assert_equal [ monday.id ], plan.deleted.map(&:id)
    assert_equal %i[group_changed added deleted groups_saved], steps(plan)
    assert_not plan.steps[0][1][:other_hour]
  end

  test "saving a stopped group starts it again, but a gym's keeps its switch" do
    group = weekly(published: false)
    assert plan(groups: [ ask_group(of: [ group ]) ]).changed.sole.published
    @provider.update!(kind: "gym")
    group.update!(sport_id: nil)
    assert_empty plan(groups: [ ask_group(of: [ group ]) ]).changed
  end

  test "a group stops its coach's private time at its hour, at every branch" do
    here, there = weekly(kind: "private", at: "17:30", to: "18:30"), weekly(branch: @zayed, kind: "private", at: "16:30", to: "17:30")
    weekly(kind: "private", at: "18:00", to: "19:00") # touching
    weekly(coach: @omar, kind: "private")
    plan = plan(groups: [ ask_group ])
    assert_equal [ here.id, there.id ].sort, plan.changed.map(&:id).sort
    assert_equal 2, plan.steps.last[1][:stopped].size
  end

  test "types and sports that aren't offered are refused" do
    @provider.update!(audiences: %w[women kids])
    assert_refused(400, "audience not offered") { plan(groups: [ ask_group ]) }
    assert_refused(400, "sport not taught") { plan(groups: [ ask_group(audience: "women", sport: "tennis") ]) }
    @provider.update!(audiences: %w[women])
    assert_equal "women", plan(groups: [ ask_group ]).added.sole.audience
  end

  # ---- One weekly time, changed by an admin

  def change_one(action, rule = nil, **form)
    input = read_form(rule, **form) if %i[create update].include?(action)
    week = load_one(rule, input)
    assert_no_trips do
      allowed = ProviderApp::AcademyService.new(week).allowed
      ProviderApp::WeeklyTimeService.new(week).change_one(action, time: week.times.find { _1.id == rule&.id }, input: input, allowed: allowed)
    end
  end

  test "an admin adds one: only it, with its sessions' steps" do
    weekly(weekday: 3)
    plan = change_one(:create, weekday: "2", member_seats: "3", note: "Bring water")
    time = plan.added.sole
    assert_equal [ @main.id, @sara.id, "group", 2, 1020, 1080, 8, 3, "mixed", sport_id("swimming"), true, "Bring water" ],
                 time.to_h.values_at(:branch_id, :coach_id, :kind, :weekday, :from, :to, :capacity, :member_seats, :audience, :sport_id, :published, :note)
    assert_equal [ [], [], 2, %i[added groups_saved] ], [ plan.changed, plan.deleted, plan.all.size, steps(plan) ]
    assert_equal %i[added], steps(change_one(:create, kind: "private"))
    assert_equal %i[added], steps(change_one(:create, published: "0"))
  end

  test "an edit changes only what the form says; seats, type and sport not sent stay" do
    [ @provider, @sara ].each { give_sports(_1, "swimming", "tennis") }
    rule = weekly(member_seats: 2, audience: "women", sport_id: sport_id("tennis"))
    plan = change_one(:update, rule, capacity: "5", audience: nil, sport: nil, start_time: "16:00")
    assert_equal [ rule.id, 960, 5, 2, "women", sport_id("tennis") ], plan.changed.sole.to_h.values_at(:id, :from, :capacity, :member_seats, :audience, :sport_id)
    assert_equal %i[edited groups_saved], steps(plan)
    assert_empty change_one(:update, rule, member_seats: nil).changed
  end

  test "an edit turns a group into private time and back" do
    group = change_one(:update, weekly(member_seats: 2), kind: "private").changed.sole
    assert_equal [ "private", nil, 0 ], [ group.kind, group.capacity, group.member_seats ]
    back = change_one(:update, weekly(kind: "private", weekday: 1), kind: "group", capacity: "6").changed.sole
    assert_equal [ "group", 6, 0 ], [ back.kind, back.capacity, back.member_seats ]
  end

  test "an admin's time gets the only type, or the one the place starts with" do
    @provider.update!(audiences: %w[women kids])
    assert_equal "women", change_one(:create, audience: nil).added.sole.audience
    @provider.update!(audiences: %w[kids])
    assert_equal "kids", change_one(:update, weekly(audience: "mixed"), audience: nil).changed.sole.audience
  end

  test "an admin chooses the sport when there are several, and one that is taught" do
    [ @provider, @sara ].each { give_sports(_1, "swimming", "tennis") }
    assert_refused(400, "sport required") { change_one(:create) }
    assert_refused(400, "sport not taught") { change_one(:create, sport: "football") }
  end

  test "publish, unpublish and remove" do
    group, hour = weekly(published: false), weekly(kind: "private", weekday: 1)
    assert_equal [ [ true ], %i[started groups_saved] ], change_one(:publish, group).then { [ _1.changed.map(&:published), steps(_1) ] }
    assert_equal [ [ false ], %i[stopped] ], change_one(:unpublish, hour).then { [ _1.changed.map(&:published), steps(_1) ] }
    removed = change_one(:destroy, hour)
    assert_equal [ [ hour.id ], %i[deleted] ], [ removed.deleted.map(&:id), steps(removed) ]
    assert_not_includes removed.all.map(&:id), hour.id
  end
end
