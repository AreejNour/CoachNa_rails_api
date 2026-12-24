require "test_helper"
require "support/weekly_times"

# A4 Task 6: a branch added or opened again at an academy timetabled per academy gets the academy-wide times.
class ProviderApp::FillBranchTimetableOrchestratorTest < ActionDispatch::IntegrationTest
  include WeeklyTimes

  setup do
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
    @provider.update_columns(schedule_by: "academy")
    groups = [ [ [ 0 ], "10:00", "11:00" ], [ [ 2 ], "09:00", "10:00" ] ].map do |days, from, to|
      { ruleIds: [], weekdays: days, startTime: from, endTime: to, audience: "mixed", seats: 6, memberSeats: 0, sport: "swimming" }
    end
    input = ProviderApp::WeeklyTimesInputValidator.call!(ActionController::Parameters.new(scope: "academy", groups: groups).permit!, schedule_by: "academy")
    ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: Provider.find(@provider.id), user: @owner, input: input)
    @timetable = AvailabilityRule.where(provider: @provider).distinct.pluck(:timetable_id).sort
  end

  def auth = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
  def copies_at(branch_id) = AvailabilityRule.uncached { AvailabilityRule.where(provider: @provider, branch_id: branch_id).to_a }
  def sessions_of(copies) = SessionSlot.uncached { SessionSlot.where(rule_id: copies.map(&:id)).to_a }

  test "a new branch gets every academy-wide time, with its own sessions from the next start on" do
    post "/provider/branches", params: { name: "Maadi" }, headers: auth, as: :json
    assert_response :created
    maadi = response.parsed_body.dig("data", "branch", "id")
    copies = copies_at(maadi)
    assert_equal @timetable, copies.map(&:timetable_id).sort
    assert(copies.all? { _1.published && _1.coach_id.nil? && _1.capacity == 6 })
    sessions = sessions_of(copies)
    assert_equal 16, sessions.size
    assert(sessions.all? { _1.starts_at >= Time.current && _1.branch_id == maadi && _1.booked_count.zero? })
  end

  test "a branch opened again gets the times again, as they are now, never in the past" do
    ProviderApp::BranchHiding.hide!(Provider.find(@provider.id), @zayed)
    assert(copies_at(@zayed.id).none?(&:published))
    main_sunday = copies_at(@main.id).find { _1.weekday == 0 }
    main_sunday.update_columns(capacity: 9) # changed while Zayed was hidden
    travel 3.days
    post "/provider/branches/#{@zayed.id}/open", headers: auth, as: :json
    assert_response :success
    copies = copies_at(@zayed.id)
    assert_equal 2, copies.size
    assert(copies.all?(&:published))
    assert_equal 9, copies.find { _1.weekday == 0 }.capacity
    coming = sessions_of(copies).select { _1.status == "open" }
    assert_equal 16, coming.size
    assert(coming.all? { _1.starts_at >= Time.current })
  end

  test "a per-coach academy's new branch gets no times, as today" do
    @provider.update_columns(schedule_by: "coach")
    post "/provider/branches", params: { name: "Maadi" }, headers: auth, as: :json
    assert_empty copies_at(response.parsed_body.dig("data", "branch", "id"))
  end

  test "hiding a branch stops only that branch's copies" do
    ProviderApp::BranchHiding.hide!(Provider.find(@provider.id), @zayed)
    assert(copies_at(@zayed.id).none?(&:published))
    assert(copies_at(@main.id).all?(&:published))
    assert_equal 16, sessions_of(copies_at(@main.id)).count { _1.status == "open" }
  end

  test "the admin adds or restores a branch: the same" do
    admin = AdminUser.create!(email: "a4-fill@coachna.app", name: "Team", password: "Secret123")
    post "/admin/login", params: { email: admin.email, password: "Secret123" }
    post admin_provider_branches_path(@provider), params: { branch: { name: "Dokki", governorate: "giza", area: "dokki", session_minutes: 60 } }
    dokki = Branch.find_by!(provider: @provider, name: "Dokki")
    assert_equal @timetable, copies_at(dokki.id).map(&:timetable_id).sort
    ProviderApp::BranchHiding.hide!(Provider.find(@provider.id), @zayed)
    post restore_admin_provider_branch_path(@provider, @zayed)
    assert(copies_at(@zayed.id).all?(&:published))
  end

  test "the fill locks the academy first" do
    sent = trips { post "/provider/branches", params: { name: "Maadi" }, headers: auth, as: :json }
    lock = sent.index { _1.match?(/FROM "providers".*FOR NO KEY UPDATE/m) }
    insert = sent.index { _1.match?(/INSERT INTO "branches"/) }
    assert lock && insert && lock < insert, "the academy's row is locked before the branch is added"
  end
end
