require "test_helper"

class Admin::ProviderCoachesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    @academy = create_provider("Stars Academy", kind: "academy", sports: %w[yoga tennis])
    @main = @academy.branches.sole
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

  def add_branch(name = "Maadi")
    @academy.branches.create!(name: name, status: "active", governorate: "cairo", area: "maadi")
  end

  def coach_params(overrides = {})
    { name: "Sara", country: "EG", phone: "1011112222", gender: "female", sports: [ "yoga" ] }.merge(overrides)
  end

  def add_coach(branch_ids: nil)
    ProviderApp::AcademyCoaches.add!(@academy, name: "Sara", phone: "+201011112222", sports: %w[yoga], branch_ids: branch_ids, details: { gender: "female" })
  end

  def publish_rule(coach, branch)
    AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @academy, branch: branch, coach: coach, kind: "group", weekday: 1,
                             start_time: "10:00", end_time: "11:00", capacity: 5, published: true)
  end

  test "requires login" do
    get new_admin_provider_coach_path(@academy)
    assert_redirected_to admin_login_path
  end

  test "add a coach to a one-branch academy" do
    sign_in
    get new_admin_provider_coach_path(@academy)
    assert_response :ok
    assert_includes response.body, "coach[sports][]"
    assert_includes response.body, "Works at Stars Academy"

    post admin_provider_coaches_path(@academy), params: { coach: coach_params }
    assert_redirected_to admin_coach_approval_path(GymUser.order(:created_at).last)
    assert_equal "Coach added. We sent them a WhatsApp message; they activate in the coach app with “Activate my account”.", flash[:notice]
    coach = @academy.gym_users.find_by!(phone: "+201011112222")
    assert_equal [ "invited", %w[yoga], [ @main.id ] ], [ coach.status, coach.sport_keys, coach.coach_branches.pluck(:branch_id) ]
  end

  test "add queues the coach's WhatsApp invite (Task 19)" do
    sign_in
    post admin_provider_coaches_path(@academy), params: { coach: coach_params }
    coach = @academy.gym_users.find_by!(phone: "+201011112222")
    invite = OutboxMessage.where(kind: "notify").map(&:payload).select { _1["type"] == "invite.coach" }.sole

    assert_equal [ { "type" => "provider", "id" => coach.id }, { "gymUserId" => coach.id } ], invite.values_at("to", "refs")
    assert_match(/We sent them a WhatsApp message/, flash[:notice])
  end

  test "add in a two-branch academy needs a branch" do
    maadi = add_branch
    sign_in
    assert_no_difference -> { GymUser.count } do
      post admin_provider_coaches_path(@academy), params: { coach: coach_params }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Check the values:"
    assert_includes response.body, "Sara"

    post admin_provider_coaches_path(@academy), params: { coach: coach_params(branch_ids: [ maadi.id ]) }
    assert_redirected_to admin_coach_approval_path(GymUser.order(:created_at).last)
    assert_equal [ maadi.id ], @academy.gym_users.find_by!(phone: "+201011112222").coach_branches.pluck(:branch_id)
  end

  test "add refuses a phone already registered" do
    add_coach.update!(status: "active")
    sign_in
    assert_no_difference -> { GymUser.count } do
      post admin_provider_coaches_path(@academy), params: { coach: coach_params(name: "Other") }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Phone already registered."
  end

  test "a coach needs at least one sport" do
    sign_in
    get new_admin_provider_coach_path(@academy)
    assert_includes response.body, "coach[sports][]"

    assert_no_difference -> { GymUser.count } do
      post admin_provider_coaches_path(@academy), params: { coach: coach_params(sports: []) }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Choose at least one sport"
  end

  test "the coach form offers only the academy's sports, with their names" do
    academy = Admin::ProviderCreation.call(admin: @admin, params: {
      kind: "academy", name: "Swim Academy", owner_name: "Swim Owner", phone: "1055557777", country: "EG", sports: %w[swimming padel],
      branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }, commission: "15", owner_coaches: "0"
    })
    sign_in
    get new_admin_provider_coach_path(academy)
    assert_response :ok
    offered = css_select('input[name="coach[sports][]"]').map { _1["value"] }
    assert_equal %w[swimming padel], offered
    assert_includes response.body, "Swimming"
    assert_includes response.body, "Padel"
  end

  test "edit name, sports and works at" do
    maadi = add_branch
    coach = add_coach(branch_ids: [ @main.id ])
    sign_in
    get edit_admin_provider_coach_path(@academy, coach)
    assert_response :ok
    assert_includes response.body, "+201011112222"

    patch admin_provider_coach_path(@academy, coach), params: { coach: { name: "Sarah", sports: [ "tennis" ], branch_ids: [ maadi.id ] } }
    assert_redirected_to admin_provider_tab_path(@academy, "coaches")
    assert_equal "Coach saved.", flash[:notice]
    coach.reload
    assert_equal [ "Sarah", %w[tennis], [ maadi.id ] ], [ coach.name, coach.sport_keys, coach.coach_branches.pluck(:branch_id) ]
  end

  test "a sport outside the academy's list is refused with a clear message" do
    coach = add_coach
    sign_in
    patch admin_provider_coach_path(@academy, coach), params: { coach: { name: "Sara", sports: [ "padel" ] } }

    assert_response :unprocessable_entity
    assert_includes response.body, "Choose the coach&#39;s sports from the academy&#39;s sports."
    assert_equal %w[yoga], coach.reload.sport_keys
    assert_equal %w[tennis yoga], @academy.reload.sport_keys.sort
  end

  test "un-ticking a branch with slots is refused" do
    maadi = add_branch
    coach = add_coach(branch_ids: [ @main.id, maadi.id ])
    publish_rule(coach, maadi)
    sign_in
    patch admin_provider_coach_path(@academy, coach), params: { coach: { name: "Sara", sports: [ "yoga" ], branch_ids: [ @main.id ] } }
    assert_response :unprocessable_entity
    assert_includes response.body, "Remove those slots first."
    assert_equal [ @main.id, maadi.id ].sort, coach.coach_branches.pluck(:branch_id).sort
  end

  test "owner can stop coaching" do
    sign_in
    patch admin_provider_coach_path(@academy, @owner), params: { coach: { name: @owner.name, also_coaches: "0" } }
    assert_redirected_to admin_provider_tab_path(@academy, "coaches")
    assert_equal false, @owner.reload.coaches
  end

  test "remove unpublishes and cancels open sessions" do
    coach = add_coach
    rule = AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @main, coach_id: coach.id, kind: "private",
                                    weekday: 1, start_time: "09:00", end_time: "10:00", published: true)
    open_slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @main, coach_id: coach.id, rule_id: rule.id, kind: "private",
                                    starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 1)
    sign_in
    post remove_admin_provider_coach_path(@academy, coach)
    assert_redirected_to admin_provider_tab_path(@academy, "coaches")
    assert_equal "Coach removed. Their weekly slots were unpublished.", flash[:notice]
    assert_equal "removed", coach.reload.status
    assert_equal false, rule.reload.published
    assert_not SessionSlot.exists?(open_slot.id)
  end

  def book_slot(slot)
    @book_seq = (@book_seq || 0) + 1
    client = Client.create!(phone: format("+2010999%05d", @book_seq), password_hash: "x", full_name: "Client #{@book_seq}")
    Booking.create!(client: client, slot: slot, provider: slot.provider, subscription_id: SecureRandom.uuid, party_size: 1, status: "booked")
  end

  test "remove is refused with a clear message when the coach has booked upcoming sessions" do
    coach = add_coach
    [ 3, 4 ].each do |days|
      book_slot(SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @main, coach_id: coach.id, kind: "private",
                                    starts_at: days.days.from_now, ends_at: days.days.from_now + 1.hour, capacity: 1, booked_count: 1))
    end
    sign_in
    post remove_admin_provider_coach_path(@academy, coach)
    assert_redirected_to admin_provider_coach_reassign_path(@academy, coach.id)
    assert_equal "This coach still has 2 booked upcoming sessions. Reassign or cancel them first.", flash[:alert]
    assert_not_equal "removed", coach.reload.status
  end

  test "remove is refused with the reason when clients hold a sport only this coach teaches" do
    coach = add_coach
    @academy.owner.update!(coaches: false)
    package = ProviderPackage.create!(provider: @academy, name: "Yoga pack", duration_days: 30, price_piastres: 80_000,
                                      session_count: 8, booking_type: "group", sport_id: Sport.find_by!(key: "yoga").id)
    client = Client.create!(phone: "+201066699002", password_hash: "h", full_name: "Holder")
    Subscription.create!(client: client, coach: nil, partner_type: "training", provider_id: @academy.id, provider_package_id: package.id,
                         status: "active", price_piastres: 80_000, commission_percent: 10, commission_piastres: 8_000, sport_id: Sport.find_by!(key: "yoga").id,
                         starts_at: 1.day.ago, ends_at: 30.days.from_now, sessions_total: 8, sessions_used: 0)
    sign_in
    post remove_admin_provider_coach_path(@academy, coach)
    assert_includes flash[:alert], "Clients still use a sport you are removing"
    assert_not_equal "removed", coach.reload.status
  end

  test "remove refusal for a single booked session uses the singular" do
    coach = add_coach
    book_slot(SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @main, coach_id: coach.id, kind: "private",
                                  starts_at: 3.days.from_now, ends_at: 3.days.from_now + 1.hour, capacity: 1, booked_count: 1))
    sign_in
    post remove_admin_provider_coach_path(@academy, coach)
    assert_redirected_to admin_provider_coach_reassign_path(@academy, coach.id)
    assert_equal "This coach still has 1 booked upcoming session. Reassign or cancel them first.", flash[:alert]
  end

  test "non-coaching owner who is ticked as also coaching gets the only branch" do
    academy = Admin::ProviderCreation.call(admin: @admin, params: {
      kind: "academy", name: "Solo Academy", owner_name: "Solo Owner", phone: "1055556666", country: "EG", sports: %w[yoga],
      branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }, commission: "15", owner_coaches: "0"
    })
    owner = academy.gym_users.owner.sole
    branch = academy.branches.sole
    assert_equal false, owner.coaches
    assert_not ProviderApp::CoachBranches.assigned?(nil, branch.id, provider: academy)
    sign_in
    get edit_admin_provider_coach_path(academy, owner)
    assert_includes response.body, "Not assigned to a branch yet"
    patch admin_provider_coach_path(academy, owner), params: { coach: { name: owner.name, also_coaches: "1", sports_given: "1", sports: [ "yoga" ] } }
    assert_redirected_to admin_provider_tab_path(academy, "coaches")
    assert_equal true, owner.reload.coaches
    assert ProviderApp::CoachBranches.assigned?(nil, branch.id, provider: academy)
    get edit_admin_provider_coach_path(academy, owner)
    assert_includes response.body, "Works at Solo Academy"
  end

  test "owner edit form explains that slots stay when un-ticking" do
    sign_in
    get edit_admin_provider_coach_path(@academy, @owner)
    assert_includes response.body, "weekly slots stay published"
  end

  test "sports_given with no sports is refused: a coach keeps at least one" do
    coach = add_coach
    sign_in
    patch admin_provider_coach_path(@academy, coach), params: { coach: { name: "Sara", sports_given: "1" } }
    assert_response :unprocessable_entity
    assert_includes response.body, "Choose at least one sport"
    assert_equal %w[yoga], coach.reload.sport_keys
  end

  test "update and remove on a deactivated academy are refused" do
    coach = add_coach
    @academy.update!(status: "deactivated")
    sign_in
    patch admin_provider_coach_path(@academy, coach), params: { coach: { name: "Changed" } }
    assert_redirected_to admin_provider_tab_path(@academy, "coaches")
    assert_equal "This academy is deactivated and can't be edited.", flash[:alert]
    assert_equal "Sara", coach.reload.name

    post remove_admin_provider_coach_path(@academy, coach)
    assert_redirected_to admin_provider_tab_path(@academy, "coaches")
    assert_equal "This academy is deactivated and can't be edited.", flash[:alert]
    assert_equal "invited", coach.reload.status
  end

  test "the owner can't be removed" do
    sign_in
    post remove_admin_provider_coach_path(@academy, @owner)
    assert_redirected_to admin_provider_tab_path(@academy, "coaches")
    assert_equal "The owner can't be removed.", flash[:alert]
    assert_not_equal "removed", @owner.reload.status
  end

  test "trainer page is refused" do
    trainer = create_provider("Captain")
    sign_in
    get new_admin_provider_coach_path(trainer)
    assert_redirected_to admin_provider_tab_path(trainer, "coaches")
    assert_equal "Only academies have coaches.", flash[:alert]
  end

  test "deactivated academy is refused" do
    @academy.update!(status: "deactivated")
    sign_in
    get new_admin_provider_coach_path(@academy)
    assert_redirected_to admin_provider_tab_path(@academy, "coaches")
    assert_predicate flash[:alert], :present?
    assert_not_equal "Only academies have coaches.", flash[:alert]
  end

  test "another academy's coach is not found" do
    other = create_provider("Other Academy", kind: "academy", sports: %w[yoga])
    sign_in
    get edit_admin_provider_coach_path(@academy, other.gym_users.owner.sole)
    assert_redirected_to admin_provider_tab_path(@academy, "coaches")
    assert_equal "Coach not found.", flash[:alert]
  end

  test "show page lists coaches with actions" do
    add_coach
    sign_in
    get admin_provider_tab_path(@academy, "coaches")
    assert_response :ok
    body = response.body
    assert_match(%r{<h2><svg class="i"[^>]*><use href="#i-users" /></svg> Coaches}, body)
    assert_includes body, "Owner"
    assert_includes body, "Invited"
    assert_includes body, "Stars Academy"
    assert body.index(@owner.name) < body.index("Sara")
    assert_includes body, remove_admin_provider_coach_path(@academy, @academy.gym_users.find_by!(phone: "+201011112222"))
    assert_not_includes body, remove_admin_provider_coach_path(@academy, @owner)
    assert_includes body, "+ Add coach"
  end

  test "the admin sets a coach's details, and a wrong number of years is refused" do
    sign_in
    coach = add_coach
    details = { gender: "female", experience_years: "8", languages: [ "", "arabic" ] }
    patch admin_provider_coach_path(@academy, coach), params: { coach: { name: "Sara", sports: [ "yoga" ] }.merge(details) }
    assert_redirected_to admin_provider_tab_path(@academy, "coaches")
    follow_redirect!
    assert_select "dd", text: "Woman · 8 years · Arabic"

    patch admin_provider_coach_path(@academy, coach), params: { coach: { name: "Sara", sports: [ "yoga" ] }.merge(details, experience_years: "lots") }
    assert_response :unprocessable_entity
    assert_select ".flash.alert", text: /Years of experience/
  end

  test "the admin sets a private coach's details on the provider page" do
    sign_in
    trainer = create_provider("Karim")
    patch admin_provider_coach_details_path(trainer), params: { coach: { gender: "male", experience_years: "", languages: [ "", "arabic", "english" ] } }
    assert_redirected_to admin_provider_path(trainer)
    assert_equal [ "male", nil, %w[arabic english] ], trainer.owner.reload.then { [ _1.gender, _1.coaching_since, _1.languages ] }
    patch admin_provider_coach_details_path(@academy), params: { coach: { gender: "male" } }
    assert_nil @owner.reload.gender
  end

  # A2: "Can use the app".
  test "the admin adds a coach without the app: active, no invite" do
    sign_in
    get new_admin_provider_coach_path(@academy)
    assert_includes response.body, "Can use the app"

    post admin_provider_coaches_path(@academy), params: { coach: coach_params(app_access: "0") }
    coach = @academy.gym_users.find_by!(phone: "+201011112222")
    assert_equal [ "active", false ], [ coach.status, coach.app_access ]
    assert_equal "Coach added without the app: they get no invite and can't sign in. Their notices go to the owner.", flash[:notice]
    assert_empty OutboxMessage.where(kind: "notify").select { _1.payload["type"] == "invite.coach" }

    get admin_provider_tab_path(@academy, "coaches")
    assert_includes response.body, "No app access"
  end

  test "the admin switches a coach's access off and on again" do
    sign_in
    coach = add_coach
    patch admin_provider_coach_path(@academy, coach), params: { coach: coach_params(app_access: "0").except(:phone, :country) }
    assert_equal false, coach.reload.app_access
    patch admin_provider_coach_path(@academy, coach), params: { coach: coach_params(app_access: "1").except(:phone, :country) }
    assert_equal [ true, "invited" ], [ coach.reload.app_access, coach.status ]
  end

  test "an edit without the app access field keeps the coach's access as it is (review M4)" do
    sign_in
    coach = add_coach
    coach.update_columns(app_access: false)
    patch admin_provider_coach_path(@academy, coach), params: { coach: coach_params.except(:phone, :country) }
    assert_equal false, coach.reload.app_access
  end

  test "the owner's edit form has no app access box" do
    sign_in
    get edit_admin_provider_coach_path(@academy, @owner)
    assert_response :ok
    assert_not_includes response.body, "Can use the app"
  end

  test "the coach form is grouped in sections under the provider tabs" do
    sign_in
    get new_admin_provider_coach_path(@academy)
    assert_select "nav.prov-tabs a.on", "Coaches"
    assert_select ".form-sec", minimum: 2
  end
end
