require "test_helper"
require "support/weekly_times"

# A4 Tasks 1 and 3: the owner's own weekly times carry the owner's id; an academy timetabled per branch saves times with no
# coach ("the academy will choose"), whose sessions have no coach either.
class ProviderApp::WeeklyTimesNoCoachTest < ActiveSupport::TestCase
  include WeeklyTimes

  setup do
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
  end

  def per_branch! = @provider.update_columns(schedule_by: "branch")
  def saving_trips(**sent)
    input = read_input(**sent)
    trips { ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: Provider.find(@provider.id), user: @owner, input: input) }.size
  end

  def read_input(**) = ProviderApp::WeeklyTimesInputValidator.call!(params(**), schedule_by: Provider.find(@provider.id).schedule_by)

  # ---- Task 1: per coach, the owner's own times

  test "per coach: the owner's own group, sent with no coach, is saved with the owner's id, and so are its sessions" do
    save(groups: [ ask_group(coach: nil) ])
    time = AvailabilityRule.find_by!(provider: @provider)
    assert_equal @owner.id, time.coach_id
    assert_equal [ @owner.id ], SessionSlot.where(rule_id: time.id).distinct.pluck(:coach_id)
  end

  test "per coach: the owner's own private week, sent with the owner's id, is the owner's" do
    save(week: ask_week({ 0 => %w[09:00 11:00] }, coach: @owner))
    assert_equal [ @owner.id ], AvailabilityRule.where(provider: @provider).distinct.pluck(:coach_id)
  end

  test "per coach: a time with no coach is nobody's, so the owner's week save leaves it alone" do
    nobodys = weekly(coach: nil, kind: "private", at: "09:00", to: "10:00")
    save(week: ask_week({ 0 => %w[11:00 12:00] }, coach: @owner))
    assert AvailabilityRule.exists?(nobodys.id)
  end

  test "a private coach's times still have no coach" do
    trainer = Provider.create!(name: "Coach", kind: "trainer", status: "approved")
    trainer.sport_ids = [ sport_id("swimming") ]
    branch = Branch.create!(provider: trainer, name: "Club", status: "active", session_minutes: 60)
    me = GymUser.create!(provider: trainer, name: "Me", phone: phone, password_hash: HASH, status: "active", is_owner: true, coaches: true)
    input = ProviderApp::WeeklyTimesInputValidator.call!(params(groups: [ ask_group(coach: nil, branch: branch) ]), schedule_by: "coach")
    ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: trainer, user: me, input: input)
    assert_equal [ nil ], AvailabilityRule.where(provider: trainer).pluck(:coach_id)
  end

  # ---- Task 3: per branch, no coach

  test "per branch: Sat 10:00-11:00 swimming, 6 seats, at Main with no coach: saved, 8 weeks of sessions with no coach" do
    per_branch!
    save(groups: [ ask_group([ 6 ], at: "10:00", to: "11:00", coach: nil, seats: 6, sport: "swimming") ])
    time = AvailabilityRule.find_by!(provider: @provider)
    assert_equal [ nil, @main.id, 6, "group" ], [ time.coach_id, time.branch_id, time.capacity, time.kind ]
    sessions = SessionSlot.where(rule_id: time.id)
    assert_equal 8, sessions.count # 8 weeks from Tuesday 1 Dec 2026: Saturdays 5 Dec .. 23 Jan
    assert_equal [ nil ], sessions.distinct.pluck(:coach_id)
    assert_equal [ 6 ], sessions.distinct.pluck(:capacity)
  end

  # Sets plan, S-Q4 (owner 2026-12-24): a time may have its own coach in every mode; the private week may not.
  test "per branch: a time sent with a coach keeps that coach; a private week with a coach is a 400" do
    per_branch!
    assert_equal @sara.id, read_input(groups: [ ask_group(coach: @sara) ]).groups.sole.coach_id
    error = assert_raises(ApiError) { read_input(week: ask_week({ 0 => %w[09:00 10:00] }, coach: @sara)) }
    assert_equal 400, error.status
  end

  # One start per time (owner 2026-12-24): two at one start are a time with two sessions; 5:00 and 5:30 may overlap.
  test "per branch: two times at the same start and branch are refused, half an hour apart both saved" do
    per_branch!
    assert_refused(409, "start taken") { save(groups: [ ask_group([ 0 ], coach: nil), ask_group([ 0 ], coach: nil, seats: 4) ]) }
    save(groups: [ ask_group([ 0 ], coach: nil), ask_group([ 0 ], coach: nil, seats: 4, at: "17:30", to: "18:30") ])
    assert_equal 2, AvailabilityRule.where(provider: @provider, branch: @main, weekday: 0).count
  end

  test "per branch: a no-coach time never clashes with the owner's or a coach's hours, nor needs a coach at the branch" do
    per_branch!
    owners = weekly(coach: @owner, kind: "private", at: "17:00", to: "18:00")
    save(groups: [ ask_group([ 0 ], coach: nil, branch: @zayed) ])
    assert owners.reload.published
    assert_equal 1, AvailabilityRule.where(provider: @provider, branch: @zayed, coach_id: nil).count
  end

  test "per branch: a private week with no coach is saved with no coach" do
    per_branch!
    save(week: ask_week({ 0 => %w[09:00 11:00] }, coach: nil))
    assert_equal [ [ nil, "private" ] ], AvailabilityRule.where(provider: @provider).distinct.pluck(:coach_id, :kind)
    assert_equal 2, AvailabilityRule.where(provider: @provider).count
  end

  test "per branch: a no-coach time may be any sport the academy offers" do
    per_branch!
    @provider.sport_ids = [ sport_id("swimming"), sport_id("tennis") ]
    save(groups: [ ask_group([ 0 ], coach: nil, sport: "tennis") ])
    assert_equal sport_id("tennis"), AvailabilityRule.find_by!(provider: @provider).sport_id
  end

  test "per branch: editing and deleting a no-coach group" do
    per_branch!
    time = weekly_with_sessions(coach: nil)
    save(groups: [ ask_group([ 0 ], of: [ time ], coach: nil, at: "18:00", to: "19:00") ])
    assert_equal "18:00", time.reload.start_time.strftime("%H:%M")
    save(groups: [ ask_group([], of: [ time ], coach: nil) ])
    assert_not AvailabilityRule.exists?(time.id)
  end

  test "per branch: as many trips for one no-coach time as for twenty" do
    per_branch!
    one = saving_trips(groups: [ ask_group([ 0 ], at: "07:00", to: "08:00", coach: nil) ])
    assert_equal one, saving_trips(groups: Array.new(20) { |i| ask_group([ i % 7 ], at: format("%02d:00", 9 + (i / 7)), to: format("%02d:45", 9 + (i / 7)), coach: nil) })
  end
end
