require "test_helper"
require "support/weekly_times"

class ProviderApp::WeeklyTimesRulesValidatorTest < ActiveSupport::TestCase
  include WeeklyTimes

  setup do
    freeze_time
    make_place
  end

  def check(user: @owner, **sent)
    input = read_input(**sent)
    loaded = ProviderApp::WeeklyTimesContext.load(provider_id: @provider.id, user_id: user.id, coach_id: input.coach_id, branch_id: input.branch_id, time_ids: input.time_ids, now: Time.current)
    week = ProviderApp::WeeklyTimesDto.new(loaded, provider: @provider, user: user)
    assert_no_trips { ProviderApp::WeeklyTimesRulesValidator.call!(week, input) }
  end

  def refused(status, message, **sent) = assert_refused(status, message) { check(**sent) }

  test "the owner saves their coach's week and groups" do
    assert_nil check(week: ask_week, groups: [ ask_group ])
  end

  test "the place can be edited now" do
    @provider.update!(status: "suspended")
    refused(409, "schedule not editable in current state", groups: [ ask_group ])
    @provider.update!(status: "pending_review")
    assert_nil check(groups: [ ask_group ])
  end

  test "the branch, the coach and the groups are this provider's" do
    other = Provider.create!(name: "Other", kind: "trainer", status: "approved")
    theirs = Branch.create!(provider: other, name: "B", status: "active")
    [ SecureRandom.uuid, "abc", nil, theirs.id ].each { |id| refused(404, "branch not found", groups: [ ask_group.merge(branchId: id) ]) }
    [ SecureRandom.uuid, "abc" ].each { |id| refused(404, "coach not found", groups: [ ask_group.merge(coachId: id) ]) }
    # One start per time (sets plan, 2026-12-24): a private time is sent as an entry too, so its id is found.
    [ SecureRandom.uuid, "abc" ].each { |id| refused(404, "not found", groups: [ ask_group.merge(ruleIds: [ id ]) ]) }
  end

  test "somebody who doesn't coach here any more" do
    @sara.update!(status: "removed")
    refused(404, "coach not found", groups: [ ask_group ])
    @sara.update!(status: "active", coaches: false)
    refused(404, "coach not found", week: ask_week)
  end

  test "nobody means the owner, so it can't go with another coach" do
    refused(400, "validation failed", week: ask_week(coach: nil), groups: [ ask_group ])
    assert_nil check(week: ask_week(coach: nil), groups: [ ask_group(coach: @owner) ])
  end

  test "staff need the permission at every branch involved, and one more to change the session length" do
    role = Role.create!(provider: @provider, name: "Desk", permissions: %w[schedule.manage])
    refused(403, "forbidden", user: @omar, groups: [ ask_group ])
    @omar.user_branch_roles.create!(role: role, branch: @main)
    assert_nil check(user: @omar, week: ask_week, groups: [ ask_group ])
    refused(403, "forbidden", user: @omar, groups: [ ask_group(of: [ weekly(branch: @zayed) ]) ])
    refused(403, "forbidden", user: @omar, week: ask_week(minutes: 30))
  end

  test "an academy coach is at the branch" do
    refused(409, "coach not at this branch", week: ask_week(coach: @omar))
    refused(409, "coach not at this branch", groups: [ ask_group(coach: @omar) ])
    @provider.update!(kind: "trainer")
    assert_nil check(week: ask_week(coach: @omar))
  end

  test "a group that stays where it is may be saved after its coach left the branch, but not get a new day" do
    group = weekly(coach: @omar)
    assert_nil check(groups: [ ask_group(of: [ group ], coach: @omar, at: "19:00", to: "20:00") ])
    assert_nil check(groups: [ ask_group([], of: [ group ], coach: @omar) ])
    refused(409, "coach not at this branch", groups: [ ask_group([ 0, 1 ], of: [ group ], coach: @omar) ])
    refused(409, "coach not at this branch", groups: [ ask_group(of: [ weekly(coach: @sara) ], coach: @omar) ])
  end

  test "a hidden branch gets no times, but its groups can be deleted; gyms as before" do
    group = weekly
    @main.update!(status: "hidden")
    refused(409, "branch is hidden", week: ask_week)
    refused(409, "branch is hidden", groups: [ ask_group ])
    assert_nil check(groups: [ ask_group([], of: [ group ]) ])
    @provider.update!(kind: "gym")
    assert_nil check(groups: [ ask_group ])
  end
end
