require "test_helper"

class Admin::ProviderBranchesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    @provider = create_provider("Captain Omar")
    @branch = @provider.branches.sole
  end

  def sign_in
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  @@seq = 0
  def create_provider(name, kind: "trainer")
    @@seq += 1
    Admin::ProviderCreation.call(admin: @admin, params: {
      kind: kind, name: name, phone: format("10%08d", @@seq), country: "EG", sports: [ "padel" ],
      branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }, commission: "15"
    })
  end

  def branch_params(overrides = {})
    { name: "Maadi Court", governorate: "cairo", area: "maadi", session_minutes: "45", description: "" }.merge(overrides)
  end

  test "requires login" do
    get new_admin_provider_branch_path(@provider)
    assert_redirected_to admin_login_path
  end

  test "new and create add an active branch with area" do
    sign_in
    get new_admin_provider_branch_path(@provider)
    assert_response :ok
    assert_includes response.body, "branch[area]"

    assert_difference -> { @provider.branches.count }, 1 do
      post admin_provider_branches_path(@provider), params: { branch: branch_params }
    end
    assert_redirected_to admin_provider_tab_path(@provider, "branches")
    assert_equal "Branch added.", flash[:notice]
    branch = @provider.branches.find_by!(name: "Maadi Court")
    assert_equal [ "active", "cairo", "maadi", 45 ], [ branch.status, branch.governorate, branch.area, branch.session_minutes ]
  end

  test "the address and what to bring are saved, shown again, and cleared when blank" do
    sign_in
    details = { street: "Street 9", building: "14", floor: "", landmark: "Blue gate", directions: "Ring twice", what_to_bring: "Swimsuit\r\nGoggles" }
    patch admin_provider_branch_path(@provider, @branch), params: { branch: branch_params(details) }
    assert_redirected_to admin_provider_tab_path(@provider, "branches")
    @branch.reload
    assert_equal [ "Street 9", "14", nil, "Blue gate", "Ring twice" ],
                 [ @branch.street, @branch.building, @branch.floor, @branch.landmark, @branch.directions ]
    assert_equal %w[Swimsuit Goggles], @branch.what_to_bring.lines.map(&:strip)

    get edit_admin_provider_branch_path(@provider, @branch)
    assert_includes response.body, "Street 9"
    assert_includes response.body, "Goggles"

    # A form without these fields leaves them alone.
    patch admin_provider_branch_path(@provider, @branch), params: { branch: branch_params }
    assert_equal "Street 9", @branch.reload.street
    patch admin_provider_branch_path(@provider, @branch), params: { branch: branch_params(what_to_bring: " ") }
    assert_nil @branch.reload.what_to_bring
  end

  test "what to bring over 500 characters says so" do
    sign_in
    patch admin_provider_branch_path(@provider, @branch), params: { branch: branch_params(what_to_bring: "a" * 501) }
    assert_response :unprocessable_entity
    assert_includes response.body, "What to bring can be up to 500 characters."
  end

  test "create with a mismatched area re-renders with the error and values" do
    sign_in
    assert_no_difference -> { Branch.count } do
      post admin_provider_branches_path(@provider), params: { branch: branch_params(governorate: "giza", area: "maadi") }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Choose a governorate and an area"
    assert_includes response.body, "Maadi Court"
  end

  test "create without an area is refused" do
    sign_in
    assert_no_difference -> { Branch.count } do
      post admin_provider_branches_path(@provider), params: { branch: branch_params(area: "") }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Choose a governorate and an area"
  end

  test "create with an invalid session length is refused" do
    sign_in
    assert_no_difference -> { Branch.count } do
      post admin_provider_branches_path(@provider), params: { branch: branch_params(session_minutes: "50") }
    end
    assert_response :unprocessable_entity
  end

  test "edit and update change name, area and session length" do
    sign_in
    get edit_admin_provider_branch_path(@provider, @branch)
    assert_response :ok
    assert_includes response.body, @branch.name

    patch admin_provider_branch_path(@provider, @branch),
          params: { branch: branch_params(name: "Renamed", description: "Nice") }
    assert_redirected_to admin_provider_tab_path(@provider, "branches")
    assert_equal "Branch saved.", flash[:notice]
    @branch.reload
    assert_equal [ "Renamed", "cairo", "maadi", 45, "Nice" ],
                 [ @branch.name, @branch.governorate, @branch.area, @branch.session_minutes, @branch.description ]

    patch admin_provider_branch_path(@provider, @branch), params: { branch: branch_params(name: "Renamed") }
    assert_nil @branch.reload.description.presence
  end

  test "update keeps other providers' branches out" do
    sign_in
    other = create_provider("Other Coach")
    other_branch = other.branches.sole
    original = other_branch.name

    get edit_admin_provider_branch_path(@provider, other_branch)
    assert_redirected_to admin_provider_tab_path(@provider, "branches")
    assert_equal "Branch not found.", flash[:alert]

    patch admin_provider_branch_path(@provider, other_branch), params: { branch: branch_params }
    assert_redirected_to admin_provider_tab_path(@provider, "branches")
    assert_equal "Branch not found.", flash[:alert]
    assert_equal original, other_branch.reload.name
  end

  test "hide hides a branch when another is active" do
    sign_in
    second = @provider.branches.create!(name: "Second", status: "active")
    post hide_admin_provider_branch_path(@provider, second)
    assert_redirected_to admin_provider_tab_path(@provider, "branches")
    assert_equal "Branch hidden.", flash[:notice]
    assert_equal "hidden", second.reload.status
  end

  test "hide of an already hidden branch is a no-op" do
    sign_in
    second = @provider.branches.create!(name: "Second", status: "hidden")
    post hide_admin_provider_branch_path(@provider, second)
    assert_equal "Branch hidden.", flash[:notice]
    assert_equal "hidden", second.reload.status
  end

  test "hide refuses the only active branch" do
    sign_in
    post hide_admin_provider_branch_path(@provider, @branch)
    assert_redirected_to admin_provider_tab_path(@provider, "branches")
    assert_equal "Can't hide the only active branch.", flash[:alert]
    assert_equal "active", @branch.reload.status
  end

  test "restore makes a hidden branch active" do
    sign_in
    second = @provider.branches.create!(name: "Second", status: "hidden")
    post restore_admin_provider_branch_path(@provider, second)
    assert_redirected_to admin_provider_tab_path(@provider, "branches")
    assert_equal "Branch restored.", flash[:notice]
    assert_equal "active", second.reload.status
  end

  test "rejected or deactivated provider cannot be edited" do
    sign_in
    { "rejected" => "This private coach is rejected and can't be edited.",
      "deactivated" => "This private coach is deactivated and can't be edited." }.each do |status, message|
      @provider.update_columns(status: status)
      get new_admin_provider_branch_path(@provider)
      assert_redirected_to admin_provider_tab_path(@provider, "branches")
      assert_equal message, flash[:alert]

      assert_no_difference -> { Branch.count } do
        post admin_provider_branches_path(@provider), params: { branch: branch_params }
      end
      assert_equal message, flash[:alert]

      get edit_admin_provider_branch_path(@provider, @branch)
      assert_equal message, flash[:alert]
      patch admin_provider_branch_path(@provider, @branch), params: { branch: branch_params }
      assert_equal message, flash[:alert]
      post hide_admin_provider_branch_path(@provider, @branch)
      assert_equal message, flash[:alert]
      post restore_admin_provider_branch_path(@provider, @branch)
      assert_equal message, flash[:alert]
    end
  end

  test "gym is refused" do
    sign_in
    gym = Provider.create!(name: "Iron Gym", status: "approved", profile_submitted_at: Time.current)
    get new_admin_provider_branch_path(gym)
    assert_redirected_to admin_provider_tab_path(gym, "branches")
    assert_equal "Only private coaches and academies can be edited here.", flash[:alert]
  end

  test "show page lists branches with actions for an editable provider and none for a deactivated one" do
    sign_in
    @provider.branches.create!(name: "Hidden One", status: "hidden")
    get admin_provider_tab_path(@provider, "branches")
    assert_includes response.body, "Branches"
    assert_includes response.body, "Add branch"
    assert_includes response.body, edit_admin_provider_branch_path(@provider, @branch)
    assert_includes response.body, hide_admin_provider_branch_path(@provider, @branch)
    assert_includes response.body, "Restore"
    assert_select ".branch-table small", "Giza · Sheikh zayed"

    @provider.update_columns(status: "deactivated")
    get admin_provider_tab_path(@provider, "branches")
    assert_includes response.body, @branch.name
    assert_not_includes response.body, "Add branch"
    assert_not_includes response.body, edit_admin_provider_branch_path(@provider, @branch)
    assert_not_includes response.body, hide_admin_provider_branch_path(@provider, @branch)
  end

  test "hide unpublishes the branch's rules and clears future open slots, keeping booked ones" do
    sign_in
    second = @provider.branches.create!(name: "Second", status: "active")
    rule = AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @provider, branch: second, kind: "private", weekday: 1,
                                    start_time: "09:00", end_time: "10:00", published: true)
    other_rule = AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @provider, branch: @branch, kind: "private", weekday: 2,
                                          start_time: "09:00", end_time: "10:00", published: true)
    open_slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @provider, branch: second, rule_id: rule.id, kind: "private",
                                    starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 1)
    booked = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @provider, branch: second, rule_id: rule.id, kind: "private",
                                 starts_at: 4.days.from_now, ends_at: 4.days.from_now + 1.hour, capacity: 1, booked_count: 1)
    other_slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @provider, branch: @branch, rule_id: other_rule.id, kind: "private",
                                     starts_at: 3.days.from_now, ends_at: 3.days.from_now + 1.hour, capacity: 1)

    post hide_admin_provider_branch_path(@provider, second)
    assert_equal "Branch hidden. Its weekly slots were unpublished.", flash[:notice]
    assert_equal false, rule.reload.published
    assert_not SessionSlot.exists?(open_slot.id)
    assert booked.reload.closed?, "takes no new bookings"
    assert other_rule.reload.published
    assert SessionSlot.exists?(other_slot.id)

    post restore_admin_provider_branch_path(@provider, second)
    assert_equal "active", second.reload.status
    assert_equal false, rule.reload.published
  end

  test "a private coach's weekly times and sessions with no coach of their own name the coach, never 'No coach yet'" do
    sign_in
    owner = @provider.gym_users.find_by!(is_owner: true)
    AvailabilityRule.create!(provider: @provider, branch: @branch, kind: "private", sport_id: sport_id("padel"), weekday: 1,
                             start_time: "09:00", end_time: "10:00", published: true)
    2.times do |i|
      SessionSlot.create!(sport_id: sport_id("padel"), provider: @provider, branch: @branch, kind: "private",
                          starts_at: (2 + i).days.from_now, ends_at: (2 + i).days.from_now + 1.hour, capacity: 1)
    end

    get admin_provider_branch_path(@provider, @branch)
    assert_response :ok
    assert_select ".ov-row small", text: /No coach yet/, count: 0
    assert_select ".ov-row small", text: /#{Regexp.escape(owner.name)}/, count: 3
  end

  test "an academy's session with no coach still says 'No coach yet'" do
    sign_in
    academy = Provider.create!(name: "Blue Wave", kind: "academy", status: "approved")
    branch = academy.branches.create!(name: "Pool", status: "active", governorate: "cairo", area: "maadi")
    SessionSlot.create!(sport_id: sport_id("padel"), provider: academy, branch: branch, kind: "group",
                        starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 5)
    get admin_provider_branch_path(academy, branch)
    assert_select ".ov-row small", text: "No coach yet", count: 1
  end

  test "the branch form is grouped in sections, with session length as chips" do
    sign_in
    get new_admin_provider_branch_path(@provider)
    assert_select "nav.prov-tabs a.on", "Branches"
    assert_select ".form-sec", minimum: 4
    assert_select ".form-sec input[type=radio][name='branch[session_minutes]']", Branch::SESSION_MINUTES.size
    assert_select ".form-sec input[type=radio][name='branch[session_minutes]'][value='60'][checked]"
  end
end
