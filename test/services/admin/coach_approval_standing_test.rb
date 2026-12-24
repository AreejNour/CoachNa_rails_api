require "test_helper"
require "support/weekly_times"

# A4 review (minor): at an academy a weekly time with no coach is nobody's ("the academy will choose"), not the owner's; at a
# private coach's place the owner is still the trainer of their no-coach times.
class Admin::CoachApprovalStandingTest < ActiveSupport::TestCase
  include WeeklyTimes

  def standing(coach) = Admin::CoachApprovalDecision.send(:standing, coach)

  test "an academy owner with only no-coach weekly times has no times of their own" do
    make_place
    weekly(coach: nil)
    assert_equal :no_times, standing(@owner)
    weekly(coach: @owner, weekday: 2)
    assert_not_equal :no_times, standing(@owner)
  end

  test "a private coach's no-coach weekly times are the owner's" do
    make_place(kind: "private_coach")
    weekly(coach: nil)
    assert_not_equal :no_times, standing(@owner)
  end
end
