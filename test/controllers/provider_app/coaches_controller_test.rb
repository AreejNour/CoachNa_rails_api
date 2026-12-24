require "test_helper"

class ProviderApp::CoachesControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @academy = make_provider(kind: "academy")
    @owner = @academy.gym_users.first
    @token = ProviderApp::AccessToken.sign(@owner.id)
  end

  def make_provider(kind:, status: "incomplete")
    @seq = (@seq || 0) + 1
    provider = Provider.create!(name: "P#{@seq}", kind: kind, status: status)
    Branch.create!(provider: provider, name: "Main", status: "active")
    GymUser.create!(provider: provider, name: "Owner #{@seq}", phone: "+20108877#{@seq.to_s.rjust(4, '0')}",
                    password_hash: HASH, is_owner: true, status: "active")
    # An academy coach's sports come from the academy's list.
    give_sports(provider, :swimming, :tennis, :yoga) if kind == "academy"
    provider
  end

  def headers(token = @token) = { "Authorization" => "Bearer #{token}" }
  def data = response.parsed_body["data"]

  def add_coach(name: "Sara", phone: "01011112222", sports: %w[swimming], token: @token)
    post "/provider/coaches", params: { name: name, phone: phone, country: "EG", gender: "female", sports: sports },
                              headers: headers(token), as: :json
  end

  test "the owner adds a coach, who starts invited with no password" do
    add_coach

    assert_response :created
    coach = data["coach"]
    assert_equal [ "Sara", "+201011112222", "invited", %w[swimming], true, false ],
                 coach.values_at("name", "phone", "status", "sports", "coaches", "isOwner")
    assert_nil GymUser.find(coach["id"]).password_hash
  end

  test "index lists the owner and coaches, not removed ones" do
    add_coach
    removed = GymUser.create!(provider: @academy, name: "Gone", phone: "+201099990000", status: "removed")

    get "/provider/coaches", headers: headers, as: :json

    assert_response :ok
    ids = data["coaches"].map { _1["id"] }
    assert_includes ids, @owner.id
    assert_not_includes ids, removed.id
    assert_equal 2, ids.size
  end

  test "a phone already used elsewhere is refused" do
    other = make_provider(kind: "trainer")
    add_coach(phone: other.gym_users.first.phone.delete_prefix("+20").prepend("0"))

    assert_response :conflict
    assert_equal "phone already registered", response.parsed_body["error"]
  end

  test "a coach can't be added without a sport" do
    add_coach(sports: [])

    assert_response :bad_request
    assert_nil GymUser.find_by(phone: "+201011112222")
  end

  test "junk sports or a missing name are refused" do
    add_coach(sports: %w[chess])
    assert_response :bad_request
    add_coach(name: "")
    assert_response :bad_request
  end

  test "the owner edits a coach's name and sports" do
    add_coach
    id = data["coach"]["id"]

    patch "/provider/coaches/#{id}", params: { name: "Sara M", sports: %w[swimming tennis] }, headers: headers, as: :json

    assert_response :ok
    assert_equal [ "Sara M", %w[swimming tennis] ], data["coach"].values_at("name", "sports")
  end

  test "giving a coach a sport the academy lacks is refused and nothing changes" do
    @academy.sport_ids = Sport.where(key: %w[swimming padel]).ids
    add_coach
    id = data["coach"]["id"]

    patch "/provider/coaches/#{id}", params: { sports: %w[football] }, headers: headers, as: :json

    assert_response :bad_request
    assert_equal "sport not in academy", response.parsed_body["error"]
    assert_equal %w[swimming], GymUser.find(id).sport_keys
    assert_equal %w[swimming padel], @academy.reload.sport_keys
  end

  test "adding a coach with a sport the academy lacks is refused" do
    @academy.sport_ids = Sport.where(key: %w[swimming]).ids
    add_coach(sports: %w[swimming football])

    assert_response :bad_request
    assert_equal "sport not in academy", response.parsed_body["error"]
    assert_nil GymUser.find_by(phone: "+201011112222")
    assert_equal %w[swimming], @academy.reload.sport_keys
  end

  test "the owner unticks I also coach" do
    patch "/provider/coaches/#{@owner.id}", params: { coaches: false }, headers: headers, as: :json

    assert_response :ok
    assert_equal false, @owner.reload.coaches
  end

  test "removing a coach marks them removed, clears sports and revokes sessions" do
    add_coach
    coach = GymUser.find(data["coach"]["id"])
    coach.update!(password_hash: HASH, status: "active")
    ProviderApp::RefreshTokens.issue(coach.id)

    delete "/provider/coaches/#{coach.id}", headers: headers, as: :json

    assert_response :ok
    coach.reload
    assert_equal [ "removed", [] ], [ coach.status, coach.sport_keys ]
    assert_equal 0, ProviderRefreshToken.where(gym_user_id: coach.id).count
  end

  test "the owner cannot be removed" do
    delete "/provider/coaches/#{@owner.id}", headers: headers, as: :json

    assert_response :conflict
    assert_equal "cannot remove the owner", response.parsed_body["error"]
  end

  test "re-adding a removed coach's phone brings the same row back as invited" do
    add_coach
    id = data["coach"]["id"]
    delete "/provider/coaches/#{id}", headers: headers, as: :json

    add_coach(name: "Sara Again", sports: %w[tennis])

    assert_response :created
    assert_equal [ id, "invited", "Sara Again", %w[tennis] ], data["coach"].values_at("id", "status", "name", "sports")
  end

  test "another academy's coach is 404" do
    other = make_provider(kind: "academy")
    theirs = other.gym_users.first

    patch "/provider/coaches/#{theirs.id}", params: { name: "X" }, headers: headers, as: :json
    assert_response :not_found
    delete "/provider/coaches/#{theirs.id}", headers: headers, as: :json
    assert_response :not_found
  end

  test "a private coach cannot use the coaches list" do
    trainer = make_provider(kind: "trainer")
    get "/provider/coaches", headers: headers(ProviderApp::AccessToken.sign(trainer.gym_users.first.id)), as: :json

    assert_response :forbidden
  end

  test "a coach who is not the owner cannot manage coaches" do
    coach = GymUser.create!(provider: @academy, name: "Coach", phone: "+201077770000", password_hash: HASH, status: "active")

    add_coach(token: ProviderApp::AccessToken.sign(coach.id))
    assert_response :forbidden
  end

  test "coaches can't be changed while under review" do
    @academy.update!(status: "pending_review")
    add_coach

    assert_response :conflict
    assert_equal "coaches not editable", response.parsed_body["error"]
  end

  test "an approved academy can still add coaches" do
    @academy.update!(status: "approved")
    add_coach

    assert_response :created
    assert_equal "approved", @academy.reload.status
  end
  test "a removed coach's phone is free for another academy" do
    add_coach
    delete "/provider/coaches/#{data['coach']['id']}", headers: headers, as: :json

    other = make_provider(kind: "academy")
    add_coach(token: ProviderApp::AccessToken.sign(other.gym_users.first.id))

    assert_response :created
    assert_equal other.id, GymUser.find(data["coach"]["id"]).provider_id
  end

  test "a removed member's access token stops working at once" do
    add_coach
    coach = GymUser.find(data["coach"]["id"])
    coach.update!(password_hash: HASH, status: "active")
    coach_token = ProviderApp::AccessToken.sign(coach.id)
    delete "/provider/coaches/#{coach.id}", headers: headers, as: :json

    get "/provider/me", headers: headers(coach_token), as: :json
    assert_response :unauthorized
  end
  test "removing a coach stops their future sessions but keeps booked ones" do
    branch = @academy.branch
    add_coach
    coach = GymUser.find(data["coach"]["id"])
    rule = AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @academy, branch: branch, coach_id: coach.id, kind: "private",
                                    weekday: 1, start_time: "09:00", end_time: "10:00", published: true)
    open_slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: branch, coach_id: coach.id, rule_id: rule.id, kind: "private",
                                    starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 1)
    one_off = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: branch, coach_id: coach.id, kind: "private",
                                  starts_at: 3.days.from_now, ends_at: 3.days.from_now + 1.hour, capacity: 1)
    booked = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: branch, coach_id: coach.id, kind: "private",
                                 starts_at: 4.days.from_now, ends_at: 4.days.from_now + 1.hour, capacity: 1, booked_count: 1)

    delete "/provider/coaches/#{coach.id}", headers: headers, as: :json

    assert_response :ok
    assert_equal false, rule.reload.published
    assert_not SessionSlot.exists?(open_slot.id)
    assert_not SessionSlot.exists?(one_off.id)
    assert SessionSlot.exists?(booked.id)
  end

  # --- branch assignment ---
  def two_branches
    @main = @academy.branches.first
    @zayed = Branch.create!(provider: @academy, name: "Zayed", status: "active")
  end

  def patch_coach(coach, body) = patch("/provider/coaches/#{coach.id}", params: body, headers: headers, as: :json)

  def make_coach(branches: [])
    coach = GymUser.create!(provider: @academy, name: "Sara", phone: "+2010#{rand(10**8).to_s.rjust(8, '0')}", status: "invited")
    coach.sport_ids = [ Sport.find_by!(key: "swimming").id ]
    branches.each { coach.coach_branches.create!(branch: _1) }
    coach
  end

  test "index returns branchIds (active only)" do
    two_branches
    hidden = Branch.create!(provider: @academy, name: "Old", status: "hidden")
    coach = make_coach(branches: [ @main, hidden ])

    get "/provider/coaches", headers: headers, as: :json

    row = data["coaches"].find { _1["id"] == coach.id }
    assert_equal [ @main.id ], row["branchIds"]
  end

  test "create with branchIds assigns them" do
    two_branches
    post "/provider/coaches", params: { name: "Sara", phone: "01011112222", country: "EG", gender: "female", sports: %w[swimming], branchIds: [ @zayed.id ] },
                              headers: headers, as: :json

    assert_response :created
    assert_equal [ @zayed.id ], data["coach"]["branchIds"]
  end

  test "create in a one-branch academy auto-assigns" do
    add_coach

    assert_response :created
    assert_equal [ @academy.branches.first.id ], data["coach"]["branchIds"]
  end

  test "create with no branches in a two-branch academy is 400" do
    two_branches
    add_coach

    assert_response :bad_request
    assert_nil GymUser.find_by(phone: "+201011112222")
  end

  test "patch branchIds replaces assignments" do
    two_branches
    coach = make_coach(branches: [ @main ])

    patch_coach(coach, { branchIds: [ @zayed.id ] })

    assert_response :ok
    assert_equal [ @zayed.id ], data["coach"]["branchIds"]
  end

  test "patch name only never checks branches" do
    two_branches
    coach = make_coach

    patch_coach(coach, { name: "Sara M" })

    assert_response :ok
    assert_equal [], data["coach"]["branchIds"]
  end

  test "patch branchIds [] in a two-branch academy is 400" do
    two_branches
    coach = make_coach(branches: [ @main ])

    patch_coach(coach, { branchIds: [] })

    assert_response :bad_request
    assert_equal [ @main.id ], coach.coach_branches.pluck(:branch_id)
  end

  test "un-assigning a branch with a weekly rule there is 409" do
    two_branches
    coach = make_coach(branches: [ @main ])
    AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @main, coach: coach, kind: "group", weekday: 1,
                             start_time: "10:00", end_time: "11:00", capacity: 5)

    patch_coach(coach, { branchIds: [ @zayed.id ] })

    assert_response :conflict
    assert_equal "coach has slots at this branch", response.parsed_body["error"]
  end

  test "un-assigning a branch with only a future booked one-off slot is 409" do
    two_branches
    coach = make_coach(branches: [ @main ])
    SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @main, coach: coach, kind: "group", starts_at: 2.days.from_now,
                        ends_at: 2.days.from_now + 1.hour, capacity: 5, booked_count: 1)

    patch_coach(coach, { branchIds: [ @zayed.id ] })

    assert_response :conflict
    assert_equal "coach has slots at this branch", response.parsed_body["error"]
  end

  test "un-assigning a branch with only past slots is fine" do
    two_branches
    coach = make_coach(branches: [ @main ])
    SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @main, coach: coach, kind: "group", starts_at: 2.days.ago,
                        ends_at: 2.days.ago + 1.hour, capacity: 5, booked_count: 1)

    patch_coach(coach, { branchIds: [ @zayed.id ] })

    assert_response :ok
    assert_equal [ @zayed.id ], data["coach"]["branchIds"]
  end

  test "owner can set their own branchIds" do
    two_branches
    @owner.sport_ids = [ Sport.find_by!(key: "swimming").id ]

    patch_coach(@owner, { branchIds: [ @main.id, @zayed.id ] })

    assert_response :ok
    assert_equal [ @main.id, @zayed.id ].sort, data["coach"]["branchIds"].sort
  end

  test "re-adding a removed coach keeps branches where they still have rules" do
    two_branches
    coach = make_coach(branches: [ @main ])
    coach.update!(phone: "+201011112222")
    AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @main, coach: coach, kind: "group", weekday: 1,
                             start_time: "10:00", end_time: "11:00", capacity: 5)
    delete "/provider/coaches/#{coach.id}", headers: headers, as: :json
    assert_response :ok

    post "/provider/coaches", params: { name: "Sara", phone: "01011112222", country: "EG", gender: "female", sports: %w[swimming], branchIds: [ @zayed.id ] },
                              headers: headers, as: :json

    assert_response :created
    assert_equal [ @main.id, @zayed.id ].sort, data["coach"]["branchIds"].sort
  end

  test "patch with an uppercased branch id is a no-op" do
    two_branches
    coach = make_coach(branches: [ @main ])
    AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @main, coach: coach, kind: "group", weekday: 1,
                             start_time: "10:00", end_time: "11:00", capacity: 5)

    patch_coach(coach, { branchIds: [ @main.id.upcase ] })

    assert_response :ok
    assert_equal [ @main.id ], data["coach"]["branchIds"]
  end

  test "a non-coaching owner may have no branches in a two-branch academy" do
    two_branches
    @owner.update!(coaches: false)

    patch_coach(@owner, { branchIds: [] })

    assert_response :ok
    assert_equal [], data["coach"]["branchIds"]
  end

  DETAILS = { gender: "female", experienceYears: 8, languages: %w[english arabic] }.freeze

  test "a coach's details are saved, kept when not sent, and cleared with null" do
    post "/provider/coaches", params: { name: "Hana", phone: "01011113333", country: "EG", gender: "female", sports: %w[yoga] }.merge(DETAILS),
                              headers: headers, as: :json
    assert_response :created
    coach = data["coach"]
    assert_equal [ "female", 8, %w[arabic english] ], coach.values_at("gender", "experienceYears", "languages")
    assert_equal Time.current.in_time_zone("Africa/Cairo").year - 8, GymUser.find(coach["id"]).coaching_since

    patch "/provider/coaches/#{coach["id"]}", params: { name: "Hana S" }, headers: headers, as: :json
    assert_equal 8, data["coach"]["experienceYears"]

    patch "/provider/coaches/#{coach["id"]}", params: { experienceYears: nil, languages: [] }, headers: headers, as: :json
    assert_response :ok
    assert_equal [ "female", nil, [] ], data["coach"].values_at("gender", "experienceYears", "languages")
  end

  test "malformed details are refused" do
    add_coach
    id = data["coach"]["id"]
    [ { gender: "x" }, { experienceYears: 61 }, { experienceYears: "8" }, { languages: %w[klingon] },
      { languages: %w[arabic arabic] }, { languages: "arabic" } ].each do |bad|
      patch "/provider/coaches/#{id}", params: bad, headers: headers, as: :json
      assert_response :bad_request, bad.inspect
    end
  end

  test "a phone added again after removal doesn't keep the old person's details" do
    add_coach
    old = GymUser.find(data["coach"]["id"])
    old.update!(gender: "male", coaching_since: 2010, languages: %w[arabic], status: "removed")
    add_coach(name: "Someone else")
    assert_equal [ "female", nil, [] ], data["coach"].values_at("gender", "experienceYears", "languages")
  end

  test "a private coach sets their own details; an academy owner doesn't" do
    trainer = make_provider(kind: "trainer")
    token = ProviderApp::AccessToken.sign(trainer.gym_users.first.id)
    patch "/provider/coach-details", params: DETAILS, headers: headers(token), as: :json
    assert_response :ok
    assert_equal [ "female", 8 ], data["user"].values_at("gender", "experienceYears")

    patch "/provider/coach-details", params: {}, headers: headers(token), as: :json
    assert_response :bad_request
    patch "/provider/coach-details", params: DETAILS, headers: headers, as: :json
    assert_response :forbidden
  end
end
