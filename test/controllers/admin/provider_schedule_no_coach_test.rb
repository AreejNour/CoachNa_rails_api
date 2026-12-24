require "test_helper"
require "support/weekly_times"

# A4 Task 3, admin: per branch the form has no coach and saves none; per academy the timetable is changed in the app only.
class Admin::ProviderScheduleNoCoachTest < ActionDispatch::IntegrationTest
  include WeeklyTimes

  setup do
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
    admin = AdminUser.create!(email: "a4-#{SecureRandom.hex(3)}@coachna.app", password: "Secret123", name: "Admin")
    post "/admin/login", params: { email: admin.email, password: "Secret123" }
  end

  def form(**) = { rule: { branch_id: @main.id, coach_id: @sara.id, kind: "group", weekday: "0", start_time: "10:00", end_time: "11:00", capacity: "6", audience: "mixed",
                           sport: "swimming", published: "1" }.merge(**) }

  test "per branch: no coach select, and a time sent with a coach is saved with none" do
    @provider.update_columns(schedule_by: "branch")
    get new_admin_provider_rule_path(@provider)
    assert_response :success
    assert_no_match "rule[coach_id]", response.body
    post admin_provider_rules_path(@provider), params: form
    time = AvailabilityRule.find_by!(provider: @provider)
    assert_nil time.coach_id
    assert_equal [ nil ], SessionSlot.where(rule_id: time.id).distinct.pluck(:coach_id)
  end

  test "per coach: the owner chosen in the form is saved with the owner's id" do
    post admin_provider_rules_path(@provider), params: form(coach_id: "")
    assert_equal @owner.id, AvailabilityRule.find_by!(provider: @provider).coach_id
  end

  test "per academy: the admin can't add or change a copy" do
    @provider.update_columns(schedule_by: "academy")
    post admin_provider_rules_path(@provider), params: form(coach_id: "")
    assert_redirected_to admin_provider_schedule_path(@provider)
    assert_equal Admin::ProviderScheduleController::ACADEMY_WIDE, flash[:alert]
    assert_equal 0, AvailabilityRule.where(provider: @provider).count
  end
end
