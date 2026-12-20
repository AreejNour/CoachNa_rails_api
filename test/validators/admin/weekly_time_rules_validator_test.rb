require "test_helper"
require "support/admin_weekly_times"

class Admin::WeeklyTimeRulesValidatorTest < ActiveSupport::TestCase
  include AdminWeeklyTimes

  setup do
    freeze_time
    make_place
  end

  def check(action, rule = nil, **form)
    input = read_form(rule, **form) if %i[create update].include?(action)
    week = load_one(rule, input)
    assert_no_trips { Admin::WeeklyTimeRulesValidator.call!(week, action, time: week.times.find { _1.id == rule&.id }, input: input) }
  end

  def refused(status, message, ...) = assert_refused(status, message) { check(...) }

  test "a good form, new and edited" do
    assert_nil check(:create)
    assert_nil check(:update, weekly)
  end

  test "the branch and the coach are this place's" do
    refused(404, "branch not found", :create, branch_id: SecureRandom.uuid)
    refused(404, "branch not found", :create, branch_id: "abc")
    refused(404, "coach not found", :create, coach_id: SecureRandom.uuid)
    refused(404, "coach not found", :create, coach_id: "abc")
  end

  test "the coach coaches here and wasn't removed, even for a time they have" do
    rule = weekly
    @sara.update!(status: "removed")
    refused(404, "coach not found", :update, rule)
    @sara.update!(status: "active", coaches: false)
    refused(404, "coach not found", :update, rule)
    assert_nil check(:update, rule, coach_id: "")
  end

  test "a hidden branch takes a draft only" do
    @main.update!(status: "hidden")
    rule = weekly(published: false)
    refused(409, "branch is hidden", :create)
    refused(409, "branch is hidden", :publish, rule)
    assert_nil check(:update, rule, published: "0")
  end

  test "a type that isn't offered" do
    @provider.update!(audiences: %w[women kids])
    refused(400, "audience not offered", :create, audience: "men")
    assert_nil check(:create, audience: nil)
    @provider.update!(audiences: %w[women])
    assert_nil check(:create, audience: "men") # every time gets the one type
  end

  test "the coach works at the branch, unless neither changed" do
    refused(409, "coach not at this branch", :create, coach_id: @omar.id)
    refused(409, "coach not at this branch", :update, weekly(weekday: 1), coach_id: @omar.id)
    refused(409, "coach not at this branch", :update, weekly(weekday: 2), branch_id: @zayed.id)
    refused(409, "coach not at this branch", :create, coach_id: "", branch_id: @zayed.id)
    assert_nil check(:update, weekly(coach: @omar))
  end

  test "a private coach works at every branch" do
    @provider.update!(kind: "trainer")
    assert_nil check(:create, branch_id: @zayed.id)
  end

  test "a removed coach's time can't be published, but can be stopped and removed" do
    rule = weekly(published: false)
    @sara.update!(status: "removed")
    refused(409, "coach removed", :publish, rule)
    assert_nil check(:unpublish, rule)
    assert_nil check(:destroy, rule)
  end

  test "one wrong thing is named before the next: branch, coach, hidden, type, coach at the branch" do
    @provider.update!(audiences: %w[women kids])
    wrong = { branch_id: "x", coach_id: "x", audience: "men" }
    refused(404, "branch not found", :create, **wrong)
    @zayed.update!(status: "hidden")
    refused(404, "coach not found", :create, **wrong, branch_id: @zayed.id)
    refused(409, "branch is hidden", :create, **wrong, branch_id: @zayed.id, coach_id: @omar.id)
    @zayed.update!(status: "active")
    refused(400, "audience not offered", :create, **wrong, branch_id: @zayed.id, coach_id: @omar.id)
    refused(409, "coach not at this branch", :create, branch_id: @zayed.id, coach_id: @omar.id, audience: "kids")
  end

  test "one that is gone" do
    rule = weekly
    week = load_one(rule)
    %i[update publish unpublish destroy].each { |action| assert_refused(404, "weekly time not found") { Admin::WeeklyTimeRulesValidator.call!(week, action, time: nil, input: nil) } }
  end
end
