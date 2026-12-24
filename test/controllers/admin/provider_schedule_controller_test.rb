require "test_helper"

class Admin::ProviderScheduleControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    @provider = create_provider("Hana Coach")
    @main = @provider.branches.sole
    @academy = create_provider("Stars Academy", kind: "academy", sports: %w[yoga])
    @a_main = @academy.branches.sole
    @owner = @academy.gym_users.owner.sole
  end

  def sign_in
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  @@seq = 0
  def create_provider(name, kind: "trainer", sports: [ "padel" ])
    @@seq += 1
    Admin::ProviderCreation.call(admin: @admin, params: {
      kind: kind, name: name, owner_name: name, phone: format("10%08d", @@seq), country: "EG", sports: sports,
      branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }, commission: "15", owner_sports: [ "yoga" ]
    })
  end

  def rule_params(overrides = {})
    { branch_id: @main.id, weekday: "0", start_time: "18:00", end_time: "19:00", kind: "group",
      capacity: "12", audience: "mixed", note: "", published: "1" }.merge(overrides).compact
  end

  def make_rule(provider, branch, attrs = {})
    AvailabilityRule.create!({ provider: provider, branch: branch, kind: "group", weekday: 0, start_time: "18:00",
                               end_time: "19:00", capacity: 12, published: true, sport_id: provider.sport_ids.first }.merge(attrs))
  end

  test "requires login" do
    get admin_provider_schedule_path(@provider)
    assert_redirected_to admin_login_path
  end

  test "private coach: add a published group slot creates sessions" do
    sign_in
    get new_admin_provider_rule_path(@provider)
    assert_response :ok
    assert_includes response.body, "rule[start_time]"

    post admin_provider_rules_path(@provider), params: { rule: rule_params }
    assert_redirected_to admin_provider_schedule_path(@provider)
    assert_equal "Weekly slot added.", flash[:notice]
    rule = @provider.availability_rules.sole
    assert_equal [ "group", 12, 0, true ], [ rule.kind, rule.capacity, rule.weekday, rule.published ]
    assert SessionSlot.where(rule_id: rule.id).exists?
  end

  test "academy: coach not at the branch is refused" do
    sara = ProviderApp::AcademyCoaches.add!(@academy, name: "Sara", phone: "+201011112222", sports: %w[yoga], branch_ids: nil, details: { gender: "female" }).tap { _1.update!(approval_status: "approved") }
    maadi = @academy.branches.create!(name: "Maadi", status: "active", governorate: "cairo", area: "maadi")
    sign_in
    assert_no_difference -> { AvailabilityRule.count } do
      post admin_provider_rules_path(@academy), params: { rule: rule_params(branch_id: maadi.id, coach_id: sara.id) }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "This coach doesn&#39;t work at that branch. Tick the branch under Coaches first."
  end

  test "academy: owner slot needs the owner at the branch" do
    sign_in
    get new_admin_provider_rule_path(@academy)
    assert_includes response.body, "#{@owner.name} (owner)"
    post admin_provider_rules_path(@academy), params: { rule: rule_params(branch_id: @a_main.id, coach_id: "") }
    assert_redirected_to admin_provider_schedule_path(@academy)
    assert_equal @owner.id, @academy.availability_rules.sole.coach_id # A4: the owner's own carry the owner's id

    maadi = @academy.branches.create!(name: "Maadi", status: "active", governorate: "cairo", area: "maadi")
    assert_no_difference -> { AvailabilityRule.count } do
      post admin_provider_rules_path(@academy), params: { rule: rule_params(branch_id: maadi.id, coach_id: "") }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "This coach doesn&#39;t work at that branch."
  end

  test "unknown branch is refused" do
    sign_in
    post admin_provider_rules_path(@provider), params: { rule: rule_params(branch_id: SecureRandom.uuid) }
    assert_response :unprocessable_entity
    assert_includes response.body, "Choose one of this provider&#39;s branches and coaches."
  end

  test "bad times are refused" do
    sign_in
    post admin_provider_rules_path(@provider), params: { rule: rule_params(start_time: "19:00", end_time: "18:00", note: "keep me") }
    assert_response :unprocessable_entity
    assert_includes response.body, "Enter a valid end time"
    assert_includes response.body, "keep me"
    assert_equal 0, AvailabilityRule.count
  end

  test "private slot ignores capacity" do
    sign_in
    post admin_provider_rules_path(@provider), params: { rule: rule_params(kind: "private", capacity: "5") }
    assert_redirected_to admin_provider_schedule_path(@provider)
    rule = @provider.availability_rules.sole
    assert_equal [ "private", nil ], [ rule.kind, rule.capacity ]
  end

  test "edit moves the time and keeps booked sessions" do
    rule = make_rule(@provider, @main)
    ProviderApp::SlotGenerator.materialize_rule(rule)
    booked = rule.session_slots.order(:starts_at).first
    booked.update!(booked_count: 1)
    sign_in
    get edit_admin_provider_rule_path(@provider, rule)
    assert_response :ok
    patch admin_provider_rule_path(@provider, rule), params: { rule: rule_params(start_time: "20:00", end_time: "21:00") }
    assert_redirected_to admin_provider_schedule_path(@provider)
    assert_equal "Weekly slot saved.", flash[:notice]
    assert_equal "20:00", rule.reload.start_time.strftime("%H:%M")
    assert SessionSlot.exists?(booked.id)
    assert_operator rule.session_slots.where(booked_count: 0).count, :>, 0
  end

  test "edit pre-fills the saved time and the current coach" do
    sara = ProviderApp::AcademyCoaches.add!(@academy, name: "Sara", phone: "+201011112222", sports: %w[yoga], branch_ids: nil, details: { gender: "female" }).tap { _1.update!(approval_status: "approved") }
    ProviderApp::CoachBranches.assign!(sara, [ @a_main.id ], provider: @academy)
    sara_rule = make_rule(@academy, @a_main, coach_id: sara.id)
    owner_rule = make_rule(@academy, @a_main, weekday: 2)
    sign_in
    get edit_admin_provider_rule_path(@academy, sara_rule)
    assert_select "input#rule_start_time[value='18:00']"
    assert_select "select#rule_coach_id option[selected][value='#{sara.id}']", text: "Sara"
    assert_select "select#rule_branch_id option[selected][value='#{@a_main.id}']"
    get edit_admin_provider_rule_path(@academy, owner_rule)
    assert_select "select#rule_coach_id option[selected][value='']"
    assert_select "select#rule_coach_id option", count: 2
  end

  test "edit of a hidden-branch rule keeps that branch" do
    maadi = @provider.branches.create!(name: "Maadi", status: "hidden", governorate: "cairo", area: "maadi")
    rule = make_rule(@provider, maadi)
    sign_in
    get edit_admin_provider_rule_path(@provider, rule)
    assert_select "select#rule_branch_id option[selected][value='#{maadi.id}']", text: "Maadi (hidden)"
    patch admin_provider_rule_path(@provider, rule),
          params: { rule: rule_params(branch_id: maadi.id, start_time: "20:00", end_time: "21:00", published: "0") }
    assert_redirected_to admin_provider_schedule_path(@provider)
    rule.reload
    assert_equal maadi.id, rule.branch_id
    assert_equal "20:00", rule.start_time.strftime("%H:%M")
  end

  test "edit of an owner rule when the owner does not coach keeps it the owner's" do
    @owner.update!(coaches: false)
    rule = make_rule(@academy, @a_main, coach_id: @owner.id) # A4: the owner's own carry the owner's id
    sign_in
    get edit_admin_provider_rule_path(@academy, rule)
    assert_select "select#rule_coach_id option[selected][value='']", text: "#{@owner.name} (owner, not coaching)"
    patch admin_provider_rule_path(@academy, rule),
          params: { rule: rule_params(branch_id: @a_main.id, coach_id: "", start_time: "20:00", end_time: "21:00") }
    assert_redirected_to admin_provider_schedule_path(@academy)
    rule.reload
    assert_equal @owner.id, rule.coach_id
    assert_equal "20:00", rule.start_time.strftime("%H:%M")
  end

  test "edit of a removed coach's rule shows the removed option and a save is refused" do
    sara = ProviderApp::AcademyCoaches.add!(@academy, name: "Sara", phone: "+201011112222", sports: %w[yoga], branch_ids: nil, details: { gender: "female" }).tap { _1.update!(approval_status: "approved") }
    ProviderApp::CoachBranches.assign!(sara, [ @a_main.id ], provider: @academy)
    rule = make_rule(@academy, @a_main, coach_id: sara.id)
    sara.update!(status: "removed")
    sign_in
    get edit_admin_provider_rule_path(@academy, rule)
    assert_select "select#rule_coach_id option[selected][value='#{sara.id}']", text: "Sara (removed)"
    patch admin_provider_rule_path(@academy, rule),
          params: { rule: rule_params(branch_id: @a_main.id, coach_id: sara.id, start_time: "20:00", end_time: "21:00") }
    assert_response :unprocessable_entity
    assert_includes response.body, "Choose one of this provider"
    assert_select "select#rule_coach_id option[selected][value='#{sara.id}']", text: "Sara (removed)"
    rule.reload
    assert_equal [ sara.id, "18:00" ], [ rule.coach_id, rule.start_time.strftime("%H:%M") ]
  end

  test "publishing a slot at a hidden branch says the branch is hidden, from the list and from the form" do
    maadi = @provider.branches.create!(name: "Maadi", status: "hidden", governorate: "cairo", area: "maadi")
    rule = make_rule(@provider, maadi, published: false)
    sign_in
    post publish_admin_provider_rule_path(@provider, rule)
    assert_redirected_to admin_provider_schedule_path(@provider)
    assert_equal "Not published: the branch Maadi is hidden. Open the branch first, then publish this slot.", flash[:alert]
    assert_not rule.reload.published

    patch admin_provider_rule_path(@provider, rule), params: { rule: rule_params(branch_id: maadi.id) }
    assert_response :unprocessable_entity
    assert_includes css_select(".flash.alert").text, "This branch is hidden"
    assert_not_includes response.body, "Tick the branch under Coaches first"
    assert_not rule.reload.published
  end

  test "a removed coach's slot can't be published" do
    sara = ProviderApp::AcademyCoaches.add!(@academy, name: "Sara", phone: "+201011112222", sports: %w[yoga], branch_ids: nil, details: { gender: "female" })
    rule = make_rule(@academy, @a_main, coach_id: sara.id)
    ProviderApp::AcademyCoaches.remove!(@academy, sara)
    sign_in
    post publish_admin_provider_rule_path(@academy, rule)
    assert_equal "Not published: this slot's coach was removed. Edit the slot and choose another coach first.", flash[:alert]
    assert_not rule.reload.published
    assert_empty rule.session_slots
  end

  test "academy list marks rules at a hidden branch" do
    maadi = @academy.branches.create!(name: "Maadi", status: "hidden", governorate: "cairo", area: "maadi")
    make_rule(@academy, maadi)
    sign_in
    get admin_provider_schedule_path(@academy)
    assert_includes response.body, "Maadi (hidden)"
  end

  test "unpublish and publish" do
    rule = make_rule(@provider, @main)
    ProviderApp::SlotGenerator.materialize_rule(rule)
    sign_in
    post unpublish_admin_provider_rule_path(@provider, rule)
    assert_equal "Weekly slot unpublished.", flash[:notice]
    assert_not rule.reload.published
    assert_equal 0, rule.session_slots.count
    post publish_admin_provider_rule_path(@provider, rule)
    assert_equal "Weekly slot published.", flash[:notice]
    assert rule.reload.published
    assert_operator rule.session_slots.count, :>, 0
  end

  test "remove keeps booked sessions" do
    rule = make_rule(@provider, @main)
    ProviderApp::SlotGenerator.materialize_rule(rule)
    booked = rule.session_slots.order(:starts_at).first
    booked.update!(booked_count: 1)
    sign_in
    get admin_provider_schedule_path(@provider)
    assert_includes response.body, "Remove this weekly slot? Its upcoming open sessions are removed; booked ones stay."
    delete admin_provider_rule_path(@provider, rule)
    assert_redirected_to admin_provider_schedule_path(@provider)
    assert_equal "Weekly slot removed.", flash[:notice]
    assert_not AvailabilityRule.exists?(rule.id)
    assert SessionSlot.exists?(booked.id)
    assert_nil booked.reload.rule_id
  end

  test "overlap at another branch saves with a heads-up" do
    second = @provider.branches.create!(name: "Maadi", status: "active", governorate: "cairo", area: "maadi")
    make_rule(@provider, second, start_time: "18:30", end_time: "19:30")
    sign_in
    assert_difference -> { AvailabilityRule.count }, 1 do
      post admin_provider_rules_path(@provider), params: { rule: rule_params }
    end
    assert_equal "Weekly slot added. Heads-up: this coach also has a slot on Sunday 18:30–19:30 at Maadi.", flash[:notice]
  end

  test "a second slot at the same branch, day and start is refused on the form; 18:30 is not" do
    make_rule(@provider, @main)
    sign_in
    assert_no_difference -> { AvailabilityRule.count } do
      post admin_provider_rules_path(@provider), params: { rule: rule_params }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "There is already a time at Sunday 18:00. Add a session to it instead."
    assert_difference -> { AvailabilityRule.count }, 1 do
      post admin_provider_rules_path(@provider), params: { rule: rule_params(start_time: "18:30", end_time: "19:30") }
    end
  end

  test "editing a slot to another slot's start is refused on the form" do
    make_rule(@provider, @main, weekday: 2, start_time: "07:00", end_time: "08:00")
    rule = make_rule(@provider, @main, weekday: 2, start_time: "09:00", end_time: "10:00")
    sign_in
    patch admin_provider_rule_path(@provider, rule), params: { rule: rule_params(weekday: "2", start_time: "07:00", end_time: "08:00") }
    assert_response :unprocessable_entity
    assert_includes response.body, "There is already a time at Tuesday 07:00. Add a session to it instead."
    assert_equal "09:00", rule.reload.start_time.strftime("%H:%M")
  end

  test "touching slots give no heads-up" do
    make_rule(@provider, @main, start_time: "19:00", end_time: "20:00")
    sign_in
    post admin_provider_rules_path(@provider), params: { rule: rule_params }
    assert_equal "Weekly slot added.", flash[:notice]
  end

  test "another provider's rule is not found" do
    other = make_rule(@academy, @a_main)
    sign_in
    patch admin_provider_rule_path(@provider, other), params: { rule: rule_params(start_time: "20:00", end_time: "21:00") }
    assert_redirected_to admin_provider_path(@provider)
    assert_equal "Weekly slot not found.", flash[:alert]
    assert_equal "18:00", other.reload.start_time.strftime("%H:%M")
  end

  test "rejected provider is refused" do
    @provider.update!(status: "rejected")
    sign_in
    get admin_provider_schedule_path(@provider)
    assert_redirected_to admin_provider_path(@provider)
    assert_equal "This private coach is rejected and can't be edited.", flash[:alert]
    assert_no_difference -> { AvailabilityRule.count } do
      post admin_provider_rules_path(@provider), params: { rule: rule_params }
    end
  end

  test "index for a private coach groups by branch" do
    second = @provider.branches.create!(name: "Maadi", status: "active", governorate: "cairo", area: "maadi")
    make_rule(@provider, @main, weekday: 3, start_time: "09:00", end_time: "10:00", kind: "private", capacity: nil, note: "Bring a mat")
    make_rule(@provider, second, audience: "women", published: false)
    sign_in
    get admin_provider_schedule_path(@provider)
    assert_response :ok
    body = response.body
    assert_includes body, @main.name
    assert_includes body, "Wednesday 09:00–10:00 · Private"
    assert_includes body, "Sunday 18:00–19:00 · Group (12) · Women-only group · Padel · Maadi · Draft"
    assert_includes body, "Bring a mat"
    assert_includes body, "Add weekly time"
    assert_select ".lf", count: 0
    assert_select "nav.prov-tabs a.on[aria-current=page]", text: "Weekly times"
    assert_select "nav.prov-tabs a[href=?]", admin_provider_sessions_path(@provider), text: "Sessions"
    assert_select ".slot-grid .slot-card", count: 2
    assert_select ".slot-card.draft", count: 1
  end

  test "index for an academy groups by coach with a branch filter" do
    sara = ProviderApp::AcademyCoaches.add!(@academy, name: "Sara", phone: "+201011112222", sports: %w[yoga], branch_ids: nil, details: { gender: "female" }).tap { _1.update!(approval_status: "approved") }
    maadi = @academy.branches.create!(name: "Maadi", status: "active", governorate: "cairo", area: "maadi")
    ProviderApp::CoachBranches.assign!(sara, [ @a_main.id, maadi.id ], provider: @academy)
    make_rule(@academy, @a_main, coach_id: sara.id)
    make_rule(@academy, maadi, coach_id: sara.id, weekday: 2, start_time: "10:00", end_time: "11:00")
    sign_in
    get admin_provider_schedule_path(@academy)
    assert_response :ok
    assert_equal [ "All", "Maadi" ], css_select("a.lf-chip").map { _1.text.strip }.values_at(0, -1)
    assert_includes response.body, "Sara"
    assert_includes response.body, "Add for Sara"
    assert_includes response.body, "Sunday 18:00–19:00"
    assert_includes response.body, "Tuesday 10:00–11:00"

    get admin_provider_schedule_path(@academy, branch: maadi.id)
    assert_includes response.body, "Tuesday 10:00–11:00"
    assert_not_includes response.body, "Sunday 18:00–19:00"
  end

  test "show page links to the schedule with counts" do
    make_rule(@provider, @main)
    make_rule(@provider, @main, weekday: 2, published: false)
    sign_in
    get admin_provider_path(@provider)
    assert_includes response.body, "Weekly schedule"
    assert_includes response.body, "2 weekly slots, 1 published"
    assert_includes response.body, admin_provider_schedule_path(@provider)
  end

  test "a locked provider's new-rule page shows the audience as text, not a select" do
    sign_in
    ProviderApp::ProviderAudience.set!(@provider, "men") # women only still chooses group or pool (D1)
    get new_admin_provider_rule_path(@provider)
    assert_response :ok
    assert_not_includes response.body, 'name="rule[audience]"'
    assert_includes response.body, "Men only (set for the whole private coach)"
  end

  test "posting mixed for a locked provider stores the provider's audience" do
    sign_in
    ProviderApp::ProviderAudience.set!(@provider, "women")
    post admin_provider_rules_path(@provider), params: { rule: rule_params(audience: "mixed") }
    assert_equal "women", @provider.availability_rules.order(:created_at).last.audience
  end

  test "locked provider: create with no audience key succeeds with the provider's audience" do
    sign_in
    ProviderApp::ProviderAudience.set!(@provider, "women")
    assert_difference -> { AvailabilityRule.count }, 1 do
      post admin_provider_rules_path(@provider), params: { rule: rule_params(audience: nil) }
    end
    assert_redirected_to admin_provider_schedule_path(@provider)
    assert_equal "women", @provider.availability_rules.order(:created_at).last.audience
  end

  test "locked provider: update with no audience key succeeds with the provider's audience" do
    rule = make_rule(@provider, @main, audience: "mixed")
    sign_in
    ProviderApp::ProviderAudience.set!(@provider, "kids")
    patch admin_provider_rule_path(@provider, rule), params: { rule: rule_params(audience: nil, capacity: "8") }
    assert_redirected_to admin_provider_schedule_path(@provider)
    assert_equal [ "kids", 8 ], [ rule.reload.audience, rule.capacity ]
  end

  # ---- D1: Women-only pool and covered pool

  test "the form offers the five choices, and saves Women-only pool as women with the whole place" do
    sign_in
    get new_admin_provider_rule_path(@provider)
    [ "Mixed", "Women-only group", "Women-only pool", "Men only", "Kids" ].each { assert_includes response.body, ">#{_1}</option>" }
    post admin_provider_rules_path(@provider), params: { rule: rule_params(audience: "women_pool") }
    assert_redirected_to admin_provider_schedule_path(@provider)
    rule = @provider.availability_rules.sole
    assert_equal [ "women", true ], [ rule.audience, rule.whole_place ]
    assert_equal [ true ], SessionSlot.where(rule_id: rule.id).distinct.pluck(:whole_place)
    get edit_admin_provider_rule_path(@provider, rule)
    assert_includes response.body, %(<option value="women_pool" selected>)
  end

  test "Women-only group stays women without the whole place, and a change to men clears it" do
    sign_in
    post admin_provider_rules_path(@provider), params: { rule: rule_params(audience: "women") }
    rule = @provider.availability_rules.sole
    assert_equal [ "women", false ], [ rule.audience, rule.whole_place ]
    patch admin_provider_rule_path(@provider, rule), params: { rule: rule_params(audience: "women_pool") }
    assert rule.reload.whole_place
    patch admin_provider_rule_path(@provider, rule), params: { rule: rule_params(audience: "men") }
    assert_equal [ "men", false ], [ rule.reload.audience, rule.whole_place ]
  end

  test "a swimming place's form has Covered pool, saved on the time and its sessions" do
    swim = create_provider("Swim Coach", sports: %w[swimming])
    sign_in
    get new_admin_provider_rule_path(swim)
    assert_includes response.body, 'name="rule[covered]"'
    post admin_provider_rules_path(swim), params: { rule: rule_params(branch_id: swim.branches.sole.id, covered: "1") }
    rule = swim.availability_rules.sole
    assert rule.covered
    assert_equal [ true ], SessionSlot.where(rule_id: rule.id).distinct.pluck(:covered)
  end

  test "covered on a padel time is refused" do
    sign_in
    get new_admin_provider_rule_path(@provider)
    assert_not_includes response.body, 'name="rule[covered]"'
    post admin_provider_rules_path(@provider), params: { rule: rule_params(covered: "1", sport: "padel") }
    assert_response :unprocessable_entity
    assert_includes response.body, "Covered pool is for swimming times."
    assert_equal 0, @provider.availability_rules.count
  end

  test "a place for women only still chooses Women-only group or Women-only pool" do
    ProviderApp::ProviderAudience.set!(@provider, "women")
    sign_in
    get new_admin_provider_rule_path(@provider)
    [ "Women-only group", "Women-only pool" ].each { assert_includes response.body, ">#{_1}</option>" }
    assert_not_includes response.body, ">Mixed</option>"
    post admin_provider_rules_path(@provider), params: { rule: rule_params(audience: "women_pool") }
    assert_equal [ "women", true ], @provider.availability_rules.sole.then { [ _1.audience, _1.whole_place ] }
  end
end
