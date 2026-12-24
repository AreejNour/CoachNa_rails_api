require "test_helper"

class ProviderApp::BranchesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "incomplete")
    @branch   = Branch.create!(provider: @provider, name: "Primary Branch", status: "active")
    @gym_user = GymUser.create!(
      provider: @provider, name: "Trainer Owner", phone: "+201099887733",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S",
      is_owner: true, status: "active"
    )
    @token = ProviderApp::AccessToken.sign(@gym_user.id)
  end

  def auth_headers = { "Authorization" => "Bearer #{@token}" }
  def data = response.parsed_body["data"]

  def assert_failure(status, message)
    assert_response status
    assert_equal({ "success" => false, "error" => message }, response.parsed_body)
  end

  def do_post(params, token: :default)
    tok     = token == :default ? @token : token
    headers = tok ? { "Authorization" => "Bearer #{tok}" } : {}
    post "/provider/branches", params: params, headers: headers, as: :json
  end

  def do_patch(id, params, token: :default)
    tok     = token == :default ? @token : token
    headers = tok ? { "Authorization" => "Bearer #{tok}" } : {}
    patch "/provider/branches/#{id}", params: params, headers: headers, as: :json
  end

  def do_delete(id, token: :default)
    tok     = token == :default ? @token : token
    headers = tok ? { "Authorization" => "Bearer #{tok}" } : {}
    delete "/provider/branches/#{id}", headers: headers, as: :json
  end

  # --- GET index ---

  test "GET index returns the provider's branches including hidden ones" do
    hidden = Branch.create!(provider: @provider, name: "Old Branch", status: "hidden")

    get "/provider/branches", headers: auth_headers, as: :json

    assert_response :ok
    ids = data["branches"].map { _1["id"] }
    assert_includes ids, @branch.id
    assert_includes ids, hidden.id
  end

  test "GET index does not return another provider's branches" do
    other = Provider.create!(name: "Other Trainer", kind: "trainer", status: "incomplete")
    other_branch = Branch.create!(provider: other, name: "Other Branch", status: "active")

    get "/provider/branches", headers: auth_headers, as: :json

    assert_response :ok
    ids = data["branches"].map { _1["id"] }
    assert_not_includes ids, other_branch.id
  end

  test "GET index without token returns 401" do
    get "/provider/branches", as: :json

    assert_failure :unauthorized, "unauthorized"
  end

  # --- address details ---

  ADDRESS = { street: "12 Nile St", building: "Tower B", floor: "3", landmark: "Next to the bank", directions: "Enter from the side gate" }.freeze

  test "an academy's first branch, added after its coaches, is where they all coach" do
    @branch.destroy!
    @provider.update!(kind: "academy")
    Role.seed_system!(@provider)
    @gym_user.update!(coaches: true)
    give_sports(@gym_user, "football")

    do_post({ name: "First" })

    assert_response :created
    assert_equal [ data["branch"]["id"] ], @gym_user.coach_branches.pluck(:branch_id)
  end

  test "hiding a branch links whoever is left without one to the only one still open" do
    @provider.update!(kind: "academy")
    @gym_user.update!(coaches: true)
    give_sports(@gym_user, "football")
    second = Branch.create!(provider: @provider, name: "Second", status: "active")
    @gym_user.coach_branches.create!(branch: second)

    delete "/provider/branches/#{second.id}", headers: auth_headers, as: :json

    assert_response :ok
    assert_includes @gym_user.coach_branches.pluck(:branch_id), @branch.id
  end

  test "POST create saves the address details and returns them" do
    do_post({ name: "Addr Branch" }.merge(ADDRESS))

    assert_response :created
    ADDRESS.each { |key, value| assert_equal value, data["branch"][key.to_s] }
    assert_equal "12 Nile St", Branch.find(data["branch"]["id"]).street
  end

  test "PATCH update with a blank landmark stores null and keeps the other fields" do
    @branch.update!(ADDRESS)
    do_patch(@branch.id, { landmark: "   " })

    assert_response :ok
    assert_nil data["branch"]["landmark"]
    assert_nil @branch.reload.landmark
    assert_equal "12 Nile St", @branch.street
  end

  test "PATCH update with null clears the field and trims values" do
    @branch.update!(ADDRESS)
    do_patch(@branch.id, { directions: nil, street: "  Tahrir St  " })

    assert_response :ok
    assert_nil @branch.reload.directions
    assert_equal "Tahrir St", @branch.street
  end

  test "address details missing from the request are left alone and returned as null on a new branch" do
    do_post({ name: "Plain" })

    assert_response :created
    %w[street building floor landmark directions].each { assert_nil data["branch"][_1] }
  end

  test "a 121-character street returns 400" do
    do_patch(@branch.id, { street: "a" * 121 })

    assert_failure :bad_request, "validation failed"
  end

  test "directions of 280 characters are saved, 281 returns 400" do
    do_patch(@branch.id, { directions: "d" * 280 })
    assert_response :ok

    do_patch(@branch.id, { directions: "d" * 281 })
    assert_failure :bad_request, "validation failed"
  end

  test "a non-string address value returns 400" do
    do_patch(@branch.id, { floor: 3 })

    assert_failure :bad_request, "validation failed"
  end

  # --- POST create ---

  test "POST create returns 201 with the branch fields and active status" do
    do_post({
      name: "Second Branch",
      genderPolicy: "mixed",
      description: "Near downtown",
      location: { lat: 30.1, lng: 31.2 }
    })

    assert_response :created
    branch = data["branch"]
    assert_equal "Second Branch", branch["name"]
    assert_equal "mixed",         branch["genderPolicy"]
    assert_equal "Near downtown",  branch["description"]
    assert_equal({ "lat" => 30.1, "lng" => 31.2 }, branch["location"])
    assert_equal "active",        branch["status"]
    assert branch["id"].present?
  end

  test "POST create persists sessionMinutes and returns it" do
    do_post({ name: "SM Branch", sessionMinutes: 45 })

    assert_response :created
    assert_equal 45, data["branch"]["sessionMinutes"]
  end

  test "POST create with invalid sessionMinutes returns 400" do
    do_post({ name: "SM Branch", sessionMinutes: 25 })

    assert_failure :bad_request, "validation failed"
  end

  test "POST create without sessionMinutes defaults to 60 in the JSON" do
    do_post({ name: "Default SM" })

    assert_response :created
    assert_equal 60, data["branch"]["sessionMinutes"]
  end

  test "POST create with blank name returns 400 validation failed" do
    do_post({ name: "   " })

    assert_failure :bad_request, "validation failed"
  end

  test "POST create with missing name returns 400 validation failed" do
    do_post({ genderPolicy: "mixed" })

    assert_failure :bad_request, "validation failed"
  end

  test "POST create with name over 100 chars returns 400 validation failed" do
    do_post({ name: "a" * 101 })

    assert_failure :bad_request, "validation failed"
  end

  test "POST create when provider status is not editable returns 409" do
    @provider.update!(status: "pending_review")

    do_post({ name: "Late Branch" })

    assert_failure :conflict, "branches not editable in current state"
  end

  test "POST create by a non-owner staff without branches.manage returns 403" do
    staff = GymUser.create!(
      provider: @provider, name: "Staff", phone: "+201099887744",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S",
      is_owner: false, status: "active"
    )
    staff_token = ProviderApp::AccessToken.sign(staff.id)

    do_post({ name: "No Perm Branch" }, token: staff_token)

    assert_failure :forbidden, "forbidden"
  end

  test "POST create without token returns 401" do
    do_post({ name: "Branch" }, token: nil)

    assert_failure :unauthorized, "unauthorized"
  end

  test "POST create with governorate and area returns both" do
    do_post({ name: "Giza Branch", governorate: "giza", area: "october" })

    assert_response :created
    assert_equal "giza", data["branch"]["governorate"]
    assert_equal "october", data["branch"]["area"]
  end

  test "POST create without area returns nulls" do
    do_post({ name: "No Area" })

    assert_nil data["branch"]["governorate"]
    assert_nil data["branch"]["area"]
  end

  test "POST create with mismatched area returns 400" do
    do_post({ name: "Bad", governorate: "giza", area: "nasr_city" })

    assert_failure :bad_request, "validation failed"
  end

  # --- PATCH update ---
  test "PATCH update clears governorate and area with nulls" do
    @branch.update!(governorate: "cairo", area: "maadi")

    do_patch(@branch.id, { governorate: nil, area: nil })

    assert_response :ok
    assert_nil data["branch"]["governorate"]
    assert_nil data["branch"]["area"]
  end

  test "PATCH update with mismatched area returns 400" do
    do_patch(@branch.id, { governorate: "giza", area: "nasr_city" })

    assert_failure :bad_request, "validation failed"
  end

  test "PATCH update omitting area leaves it unchanged" do
    @branch.update!(governorate: "cairo", area: "maadi")

    do_patch(@branch.id, { name: "Renamed" })

    assert_response :ok
    assert_equal "maadi", @branch.reload.area
    assert_equal "maadi", data["branch"]["area"]
  end


  test "PATCH update changes a field and reflects it" do
    do_patch(@branch.id, { name: "Renamed" })

    assert_response :ok
    assert_equal "Renamed", data["branch"]["name"]
    assert_equal "Renamed", @branch.reload.name
  end

  test "PATCH another provider's branch returns 404" do
    other = Provider.create!(name: "Other Trainer", kind: "trainer", status: "incomplete")
    other_branch = Branch.create!(provider: other, name: "Other Branch", status: "active")

    do_patch(other_branch.id, { name: "Hacked" })

    assert_failure :not_found, "not found"
  end

  test "PATCH without token returns 401" do
    do_patch(@branch.id, { name: "Hacked" }, token: nil)

    assert_failure :unauthorized, "unauthorized"
  end

  # --- DELETE destroy (hide) ---

  test "DELETE hides a branch and it disappears from active branches" do
    second = Branch.create!(provider: @provider, name: "Second", status: "active")

    do_delete(second.id)

    assert_response :ok
    assert_equal({ "success" => true, "data" => {} }, response.parsed_body)
    assert_equal "hidden", second.reload.status
    assert_not_includes @provider.branches.active.map(&:id), second.id
  end

  test "DELETE is idempotent when the branch is already hidden" do
    hidden = Branch.create!(provider: @provider, name: "Hidden", status: "hidden")

    do_delete(hidden.id)

    assert_response :ok
    assert_equal({ "success" => true, "data" => {} }, response.parsed_body)
  end

  test "DELETE the only active branch returns 409 and keeps it active" do
    do_delete(@branch.id)

    assert_failure :conflict, "cannot hide the only active branch"
    assert_equal "active", @branch.reload.status
  end

  test "DELETE by a non-owner staff without branches.manage returns 403 before the owned-lookup" do
    other = Provider.create!(name: "Other Trainer", kind: "trainer", status: "incomplete")
    other_branch = Branch.create!(provider: other, name: "Other Branch", status: "active")
    staff = GymUser.create!(
      provider: @provider, name: "Staff", phone: "+201099887755",
      password_hash: "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S",
      is_owner: false, status: "active"
    )
    staff_token = ProviderApp::AccessToken.sign(staff.id)

    # A cross-provider id would 404 if ownership were checked first; authorize! must win → 403.
    do_delete(other_branch.id, token: staff_token)

    assert_failure :forbidden, "forbidden"
  end

  test "DELETE another provider's branch returns 404" do
    other = Provider.create!(name: "Other Trainer", kind: "trainer", status: "incomplete")
    other_branch = Branch.create!(provider: other, name: "Other Branch", status: "active")

    do_delete(other_branch.id)

    assert_failure :not_found, "not found"
  end

  test "DELETE without token returns 401" do
    do_delete(@branch.id, token: nil)

    assert_failure :unauthorized, "unauthorized"
  end

  # --- area-only edits once approved ---

  test "PATCH area only on an approved provider saves it" do
    @provider.update!(status: "approved")

    do_patch(@branch.id, { governorate: "cairo", area: "maadi" })

    assert_response :ok
    assert_equal %w[cairo maadi], [@branch.reload.governorate, @branch.area]
  end

  test "what to bring is saved, also by an approved provider, and limited to 500 characters" do
    @provider.update!(status: "approved")
    do_patch(@branch.id, { whatToBring: " Swimsuit\nGoggles " })
    assert_response :ok
    assert_equal "Swimsuit\nGoggles", data["branch"]["whatToBring"]
    do_patch(@branch.id, { whatToBring: "a" * 501 })
    assert_failure :bad_request, "validation failed"
    do_patch(@branch.id, { whatToBring: "" })
    assert_nil @branch.reload.what_to_bring
  end

  test "PATCH landmark on an approved provider saves it" do
    @provider.update!(status: "approved")
    do_patch(@branch.id, { landmark: "By the mosque", directions: "Second door" })

    assert_response :ok
    assert_equal "By the mosque", @branch.reload.landmark
    assert_equal "Second door", @branch.directions
  end

  test "PATCH location on an approved gym returns 409" do
    @provider.update!(status: "approved", kind: "gym")
    do_patch(@branch.id, { location: { lat: 30.1, lng: 31.2 }, landmark: "x" })

    assert_response :conflict
    assert_nil @branch.reload.latitude
    assert_nil @branch.landmark
  end

  test "PATCH name on an approved gym returns 409" do
    @provider.update!(status: "approved", kind: "gym")

    do_patch(@branch.id, { name: "X" })

    assert_failure :conflict, "branches not editable in current state"
    assert_equal "Primary Branch", @branch.reload.name
  end

  test "PATCH name plus area on an approved gym returns 409 and saves nothing" do
    @provider.update!(status: "approved", kind: "gym")

    do_patch(@branch.id, { name: "X", governorate: "cairo", area: "maadi" })

    assert_failure :conflict, "branches not editable in current state"
    assert_nil @branch.reload.area
    assert_equal "Primary Branch", @branch.name
  end

  test "PATCH area only on a pending_review provider returns 409" do
    @provider.update!(status: "pending_review")

    do_patch(@branch.id, { governorate: "cairo", area: "maadi" })

    assert_failure :conflict, "branches not editable in current state"
    assert_nil @branch.reload.area
  end

  test "PATCH with name in the query string plus area body on an approved gym returns 409" do
    @provider.update!(status: "approved", kind: "gym")

    patch "/provider/branches/#{@branch.id}?name=X",
          params: { governorate: "cairo", area: "maadi" }, headers: auth_headers, as: :json

    assert_failure :conflict, "branches not editable in current state"
    @branch.reload
    assert_equal "Primary Branch", @branch.name
    assert_nil @branch.area
  end

  # --- a private coach or academy changes its branches once approved, with no new review ---

  test "an approved private coach or academy adds, changes and hides a branch; a gym can't" do
    %w[trainer academy].each do |kind|
      @provider.update!(status: "approved", kind: kind)
      do_post({ name: "Zayed #{kind}", governorate: "giza", area: "sheikh_zayed" })
      assert_response :created
      id = data["branch"]["id"]
      do_patch(id, { name: "Zayed Pool #{kind}", location: { lat: 30.1, lng: 31.2 } })
      assert_response :ok
      do_delete(id)
      assert_response :ok
      assert_equal "hidden", Branch.find(id).status
    end
    @provider.update!(kind: "gym")
    do_post({ name: "Another" })
    assert_failure :conflict, "branches not editable in current state"
  end

  test "once approved the session length is changed with the weekly times, not here" do
    @provider.update!(status: "approved")
    do_patch(@branch.id, { name: "Same length", sessionMinutes: @branch.session_minutes })
    assert_response :ok
    do_patch(@branch.id, { sessionMinutes: 90 })
    assert_failure :conflict, "branches not editable in current state"
  end

  test "hiding a branch stops its weekly times and keeps the sessions clients are in; opening it again doesn't start them" do
    @provider.update!(status: "approved")
    second = Branch.create!(provider: @provider, name: "Second", status: "active")
    rule = AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @provider, branch: second, kind: "private", weekday: 1, start_time: "09:00", end_time: "10:00", published: true)
    ProviderApp::SlotGenerator.materialize_rule(rule)
    kept = rule.session_slots.order(:starts_at).first
    client = Client.create!(phone: "+201099770001", password_hash: "h", full_name: "Mona")
    Booking.create!(client: client, slot: kept, provider: @provider, subscription_id: SecureRandom.uuid, status: "booked")
    kept.update!(booked_count: 1)

    do_delete(second.id)

    assert_response :ok
    assert_not rule.reload.published
    assert_equal [ kept.id ], second.reload.then { SessionSlot.where(branch_id: second.id).pluck(:id) }
    post "/provider/branches/#{second.id}/open", headers: auth_headers
    assert_response :ok
    assert_equal "active", data["branch"]["status"]
    assert_not rule.reload.published
  end

  test "opening a branch again needs its name free, and an editable provider" do
    hidden = Branch.create!(provider: @provider, name: "Primary Branch ", status: "hidden")
    post "/provider/branches/#{hidden.id}/open", headers: auth_headers
    assert_response :conflict
    @provider.update!(status: "pending_review")
    hidden.update!(name: "Free")
    post "/provider/branches/#{hidden.id}/open", headers: auth_headers
    assert_failure :conflict, "branches not editable in current state"
  end

  test "the owner's list says which photos each branch has" do
    second = Branch.create!(provider: @provider, name: "Second", status: "active")
    photo = ->(branch, position) { ProviderPhoto.create!(provider: @provider, branch: branch, image_key: "k", image_mime: "image/jpeg", position: position) }
    last, cover, old = photo.(second, 2), photo.(second, 1), photo.(nil, 5)
    get "/provider/branches", headers: auth_headers
    assert_equal({ @branch.id => [ old.id ], second.id => [ cover.id, last.id ] }, data["branches"].to_h { [ _1["id"], _1["photoIds"] ] })
  end

  # --- academy coaches list only the branches they are assigned to ---
  def academy_with_coach
    acad = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @main = Branch.create!(provider: acad, name: "Main", status: "active")
    @zayed = Branch.create!(provider: acad, name: "Zayed", status: "active")
    hash = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S"
    @acad_owner = GymUser.create!(provider: acad, name: "Owner", phone: "+201012370099", password_hash: hash,
                                  is_owner: true, coaches: true, status: "active")
    @sara = GymUser.create!(provider: acad, name: "Sara", phone: "+201012370001", password_hash: hash,
                            coaches: true, status: "active")
  end

  def get_branches_as(user)
    get "/provider/branches", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(user.id)}" }, as: :json
  end

  test "an academy coach sees only their assigned branches" do
    academy_with_coach
    @sara.coach_branches.create!(branch_id: @main.id)
    get_branches_as(@sara)
    assert_response :ok
    assert_equal [ @main.id ], data["branches"].map { _1["id"] }
  end

  test "an academy coach with no assignment gets an empty list" do
    academy_with_coach
    get_branches_as(@sara)
    assert_response :ok
    assert_equal [], data["branches"]
  end

  test "an academy owner still sees every branch" do
    academy_with_coach
    get_branches_as(@acad_owner)
    assert_response :ok
    assert_equal [ @main.id, @zayed.id ].sort, data["branches"].map { _1["id"] }.sort
  end

  test "an academy coach still cannot create a branch" do
    academy_with_coach
    post "/provider/branches", params: { name: "X" },
         headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@sara.id)}" }, as: :json
    assert_response :forbidden
  end

  HOURS = { "sat" => { "open" => "08:00", "close" => "22:00" }, "sun" => { "open" => "10:00", "close" => "02:00" } }.freeze

  test "opening hours are saved and cleared, also by an approved provider" do
    %w[incomplete approved].each do |status|
      @provider.update!(status: status)
      do_patch(@branch.id, { workingHours: HOURS })
      assert_response :ok
      assert_equal HOURS, data["branch"]["workingHours"]

      do_patch(@branch.id, { workingHours: nil })
      assert_response :ok
      assert_nil @branch.reload.working_hours
    end
  end

  test "opening and closing can't be the same time" do
    do_patch(@branch.id, { workingHours: { "sat" => { "open" => "08:00", "close" => "08:00" } } })
    assert_failure :bad_request, "validation failed"
    assert_nil @branch.reload.working_hours
  end

  test "a gym open around the clock keeps the hours it could always send" do
    @provider.update!(kind: "gym")
    do_patch(@branch.id, { workingHours: { sat: { open: "00:00", close: "00:00" } } })
    assert_response :success
    assert_equal({ "sat" => { "open" => "00:00", "close" => "00:00" } }, @branch.reload.working_hours)
  end

  test "an approved gym still can't change its hours without a review" do
    @provider.update!(kind: "gym", status: "approved")
    do_patch(@branch.id, { workingHours: HOURS })
    assert_failure :conflict, "branches not editable in current state"
    assert_nil @branch.reload.working_hours
  end

  test "a gym can't clear its hours" do
    @provider.update!(kind: "gym")
    @branch.update!(working_hours: HOURS)
    do_patch(@branch.id, { workingHours: nil })
    assert_response :bad_request
    assert_equal HOURS, @branch.reload.working_hours
  end

  test "an approved private coach changes a branch's description, a gym doesn't" do
    @provider.update!(status: "approved", kind: "trainer")
    do_patch(@branch.id, { description: "Quiet pool" })
    assert_response :ok
    assert_equal "Quiet pool", @branch.reload.description
    @provider.update!(kind: "gym")
    do_patch(@branch.id, { description: "Other" })
    assert_response :conflict
    assert_equal "Quiet pool", @branch.reload.description
  end
end
