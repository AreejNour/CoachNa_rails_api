require "test_helper"

class Admin::ProvidersControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
  end

  def sign_in
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  @@seq = 0
  def make_provider(name, status, phone: nil)
    @@seq += 1
    phone ||= format("+20155%07d", @@seq)
    provider = Provider.create!(name: name, status: status, profile_submitted_at: Time.current)
    GymUser.create!(provider: provider, name: name, phone: phone,
                    password_hash: "h", is_owner: true)
    provider
  end

  test "the admin area requires login" do
    get admin_providers_path
    assert_redirected_to admin_login_path
  end

  test "the provider page lists every status change, newest first, with who and why" do
    sign_in
    provider = make_provider("Blue Wave", "approved")
    Admin::ProviderDecision.suspend!(provider: provider, admin: @admin, reason: "Two complaints")
    Admin::ProviderDecision.reactivate!(provider: provider, admin: @admin, reason: "Sorted out")
    get admin_provider_path(provider)
    said = css_select("#status_changes dd").map { _1.text.squish }
    assert_equal 2, said.size
    assert_match(/Approved by Team Sorted out/, said.first)
    assert_match(/Suspended by Team Two complaints/, said.last)
  end

  test "index filters by status" do
    sign_in
    pending = make_provider("Pending Gym", "pending_review")
    approved = make_provider("Approved Gym", "approved")

    get admin_providers_path(status: "pending_review")
    assert_response :ok
    assert_includes response.body, "Pending Gym"
    assert_not_includes response.body, "Approved Gym"
  end

  test "index searches by name" do
    sign_in
    make_provider("Golden Fitness", "approved")
    make_provider("Silver Club", "approved")

    get admin_providers_path(q: "Golden")
    assert_response :ok
    assert_includes response.body, "Golden Fitness"
    assert_not_includes response.body, "Silver Club"
  end

  test "index searches by owner phone" do
    sign_in
    make_provider("Golden Fitness", "approved", phone: "+201001112233")
    make_provider("Silver Club", "approved", phone: "+209998887766")

    get admin_providers_path(q: "+201001112233")
    assert_response :ok
    assert_includes response.body, "Golden Fitness"
    assert_not_includes response.body, "Silver Club"
  end

  test "show renders a provider" do
    sign_in
    provider = make_provider("Golden Fitness", "pending_review")

    get admin_provider_path(provider)
    assert_response :ok
    assert_includes response.body, "Golden Fitness"
  end

  test "show renders breadcrumb, header and grouped cards in order" do
    sign_in
    provider = make_provider("Champions Academy", "approved")
    provider.update!(kind: "academy")

    get admin_provider_path(provider)
    assert_response :ok
    doc = Nokogiri::HTML(response.body)
    assert_equal "/admin/providers", doc.at_css(".page-back a.back-arrow")["href"]
    assert_equal "Providers › Champions Academy", doc.at_css(".page-back .crumbs").text.squish
    assert_equal "Champions Academy", doc.at_css(".prov-card h1").text
    assert doc.at_css(".prov-card .pill"), "status pill sits in the header"
    titles = ->(d) { d.css(".card-head h2").map { |h| h.text.gsub(/[^[:alnum:] ]/, "").squish.sub(/ \d+ of \d+ (approved|shown to clients)\z/, "") } }
    assert_equal [ "Profile", "Weekly schedule", "History" ], titles.(doc) & [ "Profile", "Weekly schedule", "History" ]
    { "branches" => "Branches", "coaches" => "Coaches", "packages" => "Packages", "documents" => "Documents" }.each do |tab, title|
      get admin_provider_tab_path(provider, tab)
      assert_includes titles.(Nokogiri::HTML(response.body)), title
    end
  end

  test "show warns about a missing published schedule on a pending private coach" do
    sign_in
    provider = Provider.create!(name: "Coach Nada", kind: "trainer", status: "pending_review", profile_submitted_at: Time.current)
    get admin_provider_path(provider)
    assert_response :success
    assert_match(/Still needs .*a published weekly slot on an active branch/, response.body)
    branch = Branch.create!(provider: provider, name: "Main", area: "Maadi")
    AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: provider, branch: branch, kind: "group", weekday: 0, start_time: "18:00",
                             end_time: "19:00", capacity: 12, published: true)
    get admin_provider_path(provider)
    assert_no_match(/Still needs .*a published weekly slot/, response.body)
  end

  test "show has no incomplete warning for an approved provider" do
    sign_in
    provider = Provider.create!(name: "Coach Dina", kind: "trainer", status: "approved", profile_submitted_at: Time.current)
    get admin_provider_path(provider)
    assert_not_includes response.body, "no published schedule"
  end

  test "approve sets commission and redirects" do
    sign_in
    provider = make_provider("Golden Fitness", "pending_review")

    post admin_approve_provider_path(provider), params: { commission: "20" }
    assert_redirected_to admin_provider_path(provider)
    provider.reload
    assert_equal "approved", provider.status
    assert_equal 20.0, provider.commission_percent.to_f
  end

  test "approve on an already-approved provider shows an alert and does not change it" do
    sign_in
    provider = make_provider("Golden Fitness", "approved")

    post admin_approve_provider_path(provider), params: { commission: "20" }
    follow_redirect!
    assert_equal "approved", provider.reload.status
    assert_nil provider.commission_percent
  end

  test "show lists all branches for a gym with multiple branches" do
    sign_in
    provider = make_provider("Multi Branch Gym", "pending_review")
    Branch.create!(provider: provider, name: "Downtown Branch", status: "active",
                   gender_policy: "mixed", working_hours: "8am-10pm",
                   latitude: 30.0, longitude: 31.0)
    Branch.create!(provider: provider, name: "Uptown Branch", status: "active",
                   gender_policy: "ladies_only", working_hours: "9am-9pm",
                   latitude: 30.1, longitude: 31.1)

    get admin_provider_tab_path(provider, "branches")
    assert_response :ok
    assert_includes response.body, "Downtown Branch"
    assert_includes response.body, "Uptown Branch"
  end

  test "show lists staff users and roles" do
    sign_in
    provider = make_provider("Power Gym", "approved")
    branch = Branch.create!(provider: provider, name: "Main Branch", status: "active",
                            gender_policy: "mixed", working_hours: "7am-11pm",
                            latitude: 30.0, longitude: 31.0)
    staff = GymUser.create!(provider: provider, name: "Ali Hassan", phone: "+20100999001",
                            password_hash: "h", is_owner: false, status: "active")
    role = Role.create!(provider: provider, name: "Staff", is_system: true,
                        permissions: [ "members.view", "reviews.reply" ])
    UserBranchRole.create!(gym_user: staff, role: role, branch: branch)

    get admin_provider_path(provider)
    assert_response :ok
    assert_includes response.body, "Ali Hassan"
    assert_includes response.body, "+20100999001"
    assert_includes response.body, "Staff"
    assert_includes response.body, "Main Branch"
  end
end

class Admin::ProviderDocumentsTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "docs@coachna.app", name: "Team", password: "Secret123")
    @provider = Provider.create!(name: "Coach Sara", kind: "trainer", status: "pending_review",
                                 profile_submitted_at: Time.current)
    GymUser.create!(provider: @provider, name: "Sara", phone: "+201550009991", password_hash: "h", is_owner: true)
    @dir = File.join(ProviderApp::DocumentStorage.root, "test-#{SecureRandom.hex(4)}")
    FileUtils.mkdir_p(@dir)
  end

  teardown { FileUtils.rm_rf(@dir) }

  def sign_in
    post "/admin/login", params: { email: "docs@coachna.app", password: "Secret123" }
  end

  def doc(kind: "id_front", provider: @provider, status: "pending", reason: nil, name: nil, issuer: nil,
          path: nil, bytes: "IMGDATA")
    path ||= File.join(@dir, "#{SecureRandom.hex(4)}.jpg")
    File.binwrite(path, bytes) if bytes
    Document.create!(provider: provider, kind: kind, name: name, issuer: issuer, file_path: path,
                     content_type: "image/jpeg", status: status, rejection_reason: reason)
  end

  test "show lists documents with status and reason" do
    sign_in
    doc(kind: "id_front")
    doc(kind: "certification", name: "CPR", issuer: "Red Crescent", status: "rejected", reason: "Too blurry")

    get admin_provider_tab_path(@provider, "documents")

    assert_response :ok
    assert_includes response.body, "ID front"
    assert_includes response.body, "Certification — CPR (Red Crescent)"
    assert_includes response.body, "Rejected"
    assert_includes response.body, "Too blurry"
  end

  test "show with no documents says so" do
    sign_in
    get admin_provider_tab_path(@provider, "documents")
    assert_includes response.body, "No documents uploaded."
  end

  test "document serves the file inline with no-store" do
    sign_in
    document = doc

    get admin_provider_document_path(@provider, document)

    assert_response :ok
    assert_equal "IMGDATA", response.body
    assert_includes response.headers["Cache-Control"], "no-store"
    assert_includes response.headers["Content-Disposition"], "inline"
  end

  test "document with a missing file is 404" do
    sign_in
    document = doc(bytes: nil)
    get admin_provider_document_path(@provider, document)
    assert_response :not_found
  end

  test "document outside the storage root is 404" do
    sign_in
    outside = Rails.root.join("tmp", "outside-#{SecureRandom.hex(4)}.jpg").to_s
    File.binwrite(outside, "SECRET")
    document = doc(path: outside, bytes: nil)

    get admin_provider_document_path(@provider, document)

    assert_response :not_found
  ensure
    File.delete(outside) if outside && File.exist?(outside)
  end

  test "another provider's document is 404 for every action" do
    sign_in
    other = Provider.create!(name: "Other", kind: "trainer", status: "pending_review")
    theirs = doc(provider: other)

    get admin_provider_document_path(@provider, theirs)
    assert_response :not_found
    post admin_approve_provider_document_path(@provider, theirs)
    assert_response :not_found
    post admin_reject_provider_document_path(@provider, theirs), params: { reason: "No" }
    assert_response :not_found
    assert_equal "pending", theirs.reload.status
  end

  test "approve_document approves and redirects back to the provider" do
    sign_in
    document = doc(status: "rejected", reason: "blurry")

    post admin_approve_provider_document_path(@provider, document)

    assert_redirected_to admin_provider_tab_path(@provider, "documents")
    assert_equal "ID front approved.", flash[:notice]
    assert_equal "approved", document.reload.status
  end

  test "reject_document stores the reason" do
    sign_in
    document = doc

    post admin_reject_provider_document_path(@provider, document), params: { reason: "Too blurry" }

    assert_redirected_to admin_provider_tab_path(@provider, "documents")
    document.reload
    assert_equal "rejected", document.status
    assert_equal "Too blurry", document.rejection_reason
  end

  test "reject_document with a blank reason shows an alert and changes nothing" do
    sign_in
    document = doc

    post admin_reject_provider_document_path(@provider, document), params: { reason: "  " }

    assert_redirected_to admin_provider_tab_path(@provider, "documents")
    assert_equal "Write a reason telling the coach what to fix.", flash[:alert]
    assert_equal "pending", document.reload.status
  end

  test "approve notice uses the kind" do
    sign_in
    post admin_approve_provider_path(@provider), params: { commission: "20" }
    assert_equal "Private coach approved.", flash[:notice]
  end

  test "document actions require login" do
    document = doc
    get admin_provider_document_path(@provider, document)
    assert_redirected_to admin_login_path
    post admin_approve_provider_document_path(@provider, document)
    assert_redirected_to admin_login_path
  end

  def valid_params(overrides = {})
    {
      kind: "trainer", name: "Captain Omar", phone: "1001234567", country: "EG", email: "omar@example.com",
      sports: [ "padel" ], commission: "15",
      branches: { "0" => { name: "Zayed Padel", governorate: "giza", area: "sheikh_zayed" } }
    }.merge(overrides)
  end

  test "new shows the private coach form" do
    sign_in
    get admin_new_provider_path(kind: "trainer")
    assert_response :ok
    assert_includes response.body, "New private coach"
    assert_includes response.body, "sheikh_zayed"
  end

  test "new academy form has the owner-also-coaches box ticked" do
    sign_in
    get admin_new_provider_path(kind: "academy")
    assert_response :ok
    assert_includes response.body, "New academy"
    assert_includes response.body, 'name="provider[owner_coaches]"'
    assert_match(/name="provider\[owner_coaches\]" value="1"[^>]*checked/, response.body)
  end

  test "new with an unknown kind falls back to private coach" do
    sign_in
    get admin_new_provider_path(kind: "gym")
    assert_response :ok
    assert_includes response.body, "New private coach"
  end

  test "create redirects to the new provider page with a notice" do
    sign_in
    post admin_providers_path, params: { provider: valid_params }
    provider = Provider.order(:created_at).last
    assert_redirected_to admin_provider_path(provider)
    follow_redirect!
    assert_includes response.body, "Private coach created and approved."
  end

  test "create with errors re-renders the form with values kept" do
    sign_in
    post admin_providers_path, params: { provider: valid_params.merge(commission: "200") }
    assert_response :unprocessable_entity
    assert_includes response.body, "Commission must be a number from 0 to 100."
    assert_includes response.body, "Choose the files again."
    assert_includes response.body, valid_params[:name]
  end

  test "invalid create re-renders every branch box with its values" do
    sign_in
    branches = { "0" => { name: "Main", governorate: "giza", area: "sheikh_zayed" },
                 "1" => { name: "Maadi Studio", governorate: "cairo", area: "" } }
    assert_no_difference "Provider.count" do
      post admin_providers_path, params: { provider: valid_params(branches: branches) }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Branch 2: choose a governorate and area."
    assert_includes response.body, 'name="provider[branches][0][name]" value="Main"'
    assert_includes response.body, 'name="provider[branches][1][name]" value="Maadi Studio"'
    assert_select "input[type=radio][name='provider[branches][1][governorate]'][value=cairo][checked]"
  end

  # Look of the create form (board AProviderNew): a kind switch, sections, chips for the few options.
  test "the new academy form has the kind switch, six sections and chips" do
    sign_in
    get admin_new_provider_path(kind: "academy")
    assert_select ".kind-switch a[aria-current=page]", /Academy/
    assert_select ".kind-switch a[href=?]", admin_new_provider_path(kind: "trainer"), /Private coach/
    assert_select "form .card .form-sec", 6
    assert_select ".form-sec-label h2", /Who it's for/
    assert_select "label.chip-radio input[type=checkbox][name='provider[audiences][]']", Provider::AUDIENCES.size
    assert_select "label.chip-radio input[type=checkbox][name='provider[sports][]']", Sport.count
    assert_select "label.chip-radio input[type=checkbox][name='provider[owner_sports][]']", Sport.count
    assert_select ".switch-row input[type=checkbox][name='provider[owner_coaches]'][checked]"
    assert_select ".switch-row input[type=checkbox][name='provider[people_of_determination]']"
    assert_select "label.chip-radio input[type=radio][name='provider[branches][0][governorate]']", ProviderApp::Areas::LIST.size
    assert_select ".in-suffix input[name='provider[commission]'] + span", "%"
    assert_select ".in-suffix input[name='provider[single_group_egp]'] + span", "EGP"
    assert_select ".doc-drop input[type=file][name='provider[commercial_registration]']"
    assert_select "button[type=submit]", /Create academy/
  end

  test "the new private coach form picks its one sport with chips" do
    sign_in
    get admin_new_provider_path(kind: "trainer")
    assert_select ".kind-switch a[aria-current=page]", /Private coach/
    assert_select "form .card .form-sec", 6
    assert_select "label.chip-radio input[type=radio][name='provider[sports][]'][required]", Sport.count
    assert_select "select[name='provider[sports][]']", 0
    assert_select ".doc-drop input[type=file][name='provider[certification]']"
  end

  test "index shows the two create buttons" do
    sign_in
    get admin_providers_path
    assert_includes response.body, "New private coach"
    assert_includes response.body, "New academy"
    get admin_providers_path(q: "zzzz-no-match")
    assert_includes response.body, "No providers match this view."
  end

  test "new and create require login" do
    get admin_new_provider_path
    assert_redirected_to admin_login_path
    post admin_providers_path, params: { provider: valid_params }
    assert_redirected_to admin_login_path
  end

  def created_provider
    admin = AdminUser.first || AdminUser.create!(name: "A", email: "a_#{SecureRandom.hex(3)}@example.com", password: "password123")
    Admin::ProviderCreation.call(admin: admin, params: {
      kind: "trainer", name: "Captain Omar", phone: "1001234567", country: "EG", sports: [ "padel" ],
      branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }, commission: "15"
    })
  end

  test "show says the owner is invited and shows the edit form" do
    sign_in
    provider = created_provider
    get admin_provider_path(provider)
    assert_includes response.body, "Invited — not activated yet"
    assert_includes response.body, %(action="#{admin_provider_owner_path(provider)}")
    assert_includes response.body, "Activate my account"
    get admin_provider_tab_path(provider, "branches")
    assert_select ".branch-table small", "Giza · Sheikh zayed"
  end

  test "show uses a dash for a branch with no governorate or area" do
    sign_in
    provider = created_provider
    provider.branches.sole.update_columns(governorate: nil, area: nil)
    get admin_provider_tab_path(provider, "branches")
    assert_select ".branch-table small", "—"
  end

  test "show says active and hides the form for an active owner" do
    sign_in
    provider = created_provider
    provider.owner.update!(status: "active")
    get admin_provider_path(provider)
    assert_includes response.body, "<dt>Account</dt><dd>Active</dd>"
    assert_not_includes response.body, "Invited — not activated yet"
    # Only the email form: the activated owner's name and phone are theirs.
    assert_not_includes response.body, 'name="owner[phone]"'
    assert_includes response.body, 'name="owner[email]"'
  end

  test "update_owner redirects with notice or alert" do
    sign_in
    provider = created_provider
    texts = capture_texts { patch admin_provider_owner_path(provider), params: { owner: { name: "Omar Hassan", phone: "1009876543", country: "EG" } } }
    assert_redirected_to admin_provider_path(provider)
    assert_match(/\AOwner updated\. We sent the owner a WhatsApp message/, flash[:notice])
    assert_equal 1, texts.size
    # The same phone again: nothing to send.
    texts = capture_texts { patch admin_provider_owner_path(provider), params: { owner: { name: "Omar H", phone: "1009876543", country: "EG" } } }
    assert_empty texts
    assert_equal "Owner updated.", flash[:notice]
    patch admin_provider_owner_path(provider), params: { owner: { name: "", phone: "1009876543", country: "EG" } }
    assert_redirected_to admin_provider_path(provider)
    assert_equal "Name is invalid.", flash[:alert]
  end

  test "create stores the chosen audience, defaulting to mixed" do
    sign_in
    post admin_providers_path, params: { provider: valid_params(audience: "women") }
    assert_equal "women", Provider.order(:created_at).last.audience
    post admin_providers_path, params: { provider: valid_params(phone: "1001234568", email: "o2@example.com") }
    assert_equal "mixed", Provider.order(:created_at).last.audience
  end

  test "create with an unknown audience re-renders the form and creates nothing" do
    sign_in
    assert_no_difference "Provider.count" do
      post admin_providers_path, params: { provider: valid_params(audience: "teens") }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Choose who this is for"
  end

  test "the new form has the who-is-this-for select" do
    sign_in
    get admin_new_provider_path(kind: "academy")
    assert_includes response.body, 'name="provider[audiences][]"'
    assert_includes response.body, "Tick one or more. Each session is for one of them"
  end

  test "update_audience sets kids, rewrites rules and says so" do
    sign_in
    provider = created_provider
    rule = AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: provider, branch: provider.branches.sole, kind: "group", weekday: 0,
                                    start_time: "18:00", end_time: "19:00", capacity: 5, published: true)
    patch admin_provider_audience_path(provider), params: { audience: "kids" }
    assert_redirected_to admin_provider_tab_path(provider, "settings")
    assert_equal "Who this is for: Kids. Upcoming sessions without bookings were updated.", flash[:notice]
    assert_equal "kids", provider.reload.audience
    assert_equal "kids", rule.reload.audience
    patch admin_provider_audience_path(provider), params: { audience: "mixed" }
    assert_equal "Who this is for: Mixed, Women only, Men only, Kids.", flash[:notice]
  end

  test "update_audience says to try again when the sessions keep changing while it saves" do
    sign_in
    provider = created_provider
    busy = ->(**) { raise ApiError.new(409, "schedule changed, try again") }
    swap_method(ProviderApp::ChangePlaceAudienceOrchestrator, :call, busy) do
      patch admin_provider_audience_path(provider), params: { audience: "kids" }
    end
    assert_redirected_to admin_provider_tab_path(provider, "settings")
    assert_equal "Sessions of this place changed while saving. Nothing was saved: try again.", flash[:alert]
    assert_not_equal "kids", provider.reload.audience
  end

  test "update_audience saves several types and refuses none" do
    provider = Provider.create!(name: "Types Academy", kind: "academy", status: "approved")
    sign_in
    patch admin_provider_audience_path(provider), params: { audiences: [ "", "women", "kids" ] }
    assert_equal %w[women kids], provider.reload.audiences
    assert_match "Women only, Kids", flash[:notice]
    patch admin_provider_audience_path(provider), params: { audiences: [ "" ] }
    assert_equal "Choose who this is for", flash[:alert]
    assert_equal %w[women kids], provider.reload.audiences
  end

  test "update_audience on a rejected provider alerts and changes nothing" do
    sign_in
    provider = created_provider
    provider.update!(status: "rejected")
    patch admin_provider_audience_path(provider), params: { audience: "men" }
    assert_redirected_to admin_provider_tab_path(provider, "settings")
    assert_equal "This private coach is rejected and can't be edited.", flash[:alert]
    assert_equal "mixed", provider.reload.audience
  end

  # B: the page edits the age rules list; the old children's ages are neither shown nor saved.
  test "update_audience leaves out the old children's ages; the page edits the age rules" do
    sign_in
    provider = created_provider
    patch admin_provider_audience_path(provider), params: { audience: "mixed", child_min_age: "5", child_max_age: "14" }
    assert_equal "Who this is for: Mixed, Women only, Men only, Kids.", flash[:notice]
    get admin_provider_tab_path(provider, "settings")
    assert_select "input[name=child_min_age]", 0
    assert_select "input[name='rules[0][min]']"
  end

  test "update_audience with a bad value alerts" do
    sign_in
    provider = created_provider
    patch admin_provider_audience_path(provider), params: { audience: "teens" }
    assert_equal "Choose who this is for", flash[:alert]
    assert_equal "mixed", provider.reload.audience
  end

  test "create stores the single-session prices in piastres, blank means not offered" do
    sign_in
    post admin_providers_path, params: { provider: valid_params(single_group_egp: "150", single_private_egp: "400.50") }
    provider = Provider.order(:created_at).last
    assert_equal 15_000, provider.single_group_price_piastres
    assert_equal 40_050, provider.single_private_price_piastres
    post admin_providers_path, params: { provider: valid_params(phone: "1001234568", email: "o2@example.com", single_group_egp: "", single_private_egp: "") }
    provider = Provider.order(:created_at).last
    assert_nil provider.single_group_price_piastres
    assert_nil provider.single_private_price_piastres
  end

  test "create with an invalid single price re-renders and creates nothing" do
    sign_in
    [ "0", "-5", "abc", "10.999" ].each do |bad|
      assert_no_difference "Provider.count" do
        post admin_providers_path, params: { provider: valid_params(single_group_egp: bad) }
      end
      assert_response :unprocessable_entity
      assert_includes response.body, "Single group session price"
    end
  end

  test "the new form has the two single-session price fields" do
    sign_in
    get admin_new_provider_path(kind: "trainer")
    assert_includes response.body, 'name="provider[single_group_egp]"'
    assert_includes response.body, 'name="provider[single_private_egp]"'
  end

  test "update_single_prices saves, clears and rejects bad values" do
    sign_in
    provider = created_provider
    get admin_provider_tab_path(provider, "settings")
    assert_includes response.body, admin_provider_single_prices_path(provider)
    patch admin_provider_cancel_rules_path(provider), params: { free_hours: "24", late_switch: "0", late_returns: "1" }
    assert_redirected_to admin_provider_tab_path(provider, "settings")
    assert_equal({ freeHours: 24, lateSwitch: false, lateReturns: true }, ProviderApp::CancelRules.json(provider.reload))
    patch admin_provider_cancel_rules_path(provider), params: { free_hours: "48", late_switch: "0", late_returns: "1" }
    assert_match(/Choose one of the listed options/, flash[:alert])
    assert_equal 24, provider.reload.cancel_free_hours

    patch admin_provider_single_prices_path(provider), params: { single_group_egp: "120", single_private_egp: "300" }
    assert_redirected_to admin_provider_tab_path(provider, "settings")
    assert_equal [ 12_000, 30_000 ], provider.reload.then { [ _1.single_group_price_piastres, _1.single_private_price_piastres ] }
    patch admin_provider_single_prices_path(provider), params: { single_group_egp: "", single_private_egp: "300" }
    assert_nil provider.reload.single_group_price_piastres
    assert_equal 30_000, provider.single_private_price_piastres
    patch admin_provider_single_prices_path(provider), params: { single_group_egp: "-3", single_private_egp: "300" }
    assert_redirected_to admin_provider_tab_path(provider, "settings")
    assert_equal 30_000, provider.reload.single_private_price_piastres
    assert_nil provider.single_group_price_piastres
    provider.update!(status: "rejected")
    patch admin_provider_single_prices_path(provider), params: { single_group_egp: "99" }
    assert_nil provider.reload.single_group_price_piastres
  end

  # A1: the admin shows or hides an academy's coaches from clients. (Hiding also needs the owner's documents: waits for A3 Task 1.)
  test "update_coach_visibility hides and shows an academy's coaches" do
    sign_in
    provider = created_provider
    provider.update!(kind: "academy")
    get admin_provider_tab_path(provider, "settings")
    assert_includes response.body, admin_provider_coach_visibility_path(provider)
    assert_includes response.body, "Show coaches to clients"
    patch admin_provider_coach_visibility_path(provider), params: { show_coaches: "0" }
    assert_redirected_to admin_provider_tab_path(provider, "settings")
    assert_match(/Coaches hidden/, flash[:notice])
    assert_equal false, provider.reload.show_coaches
    patch admin_provider_coach_visibility_path(provider), params: { show_coaches: "1" }
    assert_match(/Coaches shown/, flash[:notice])
    assert_equal true, provider.reload.show_coaches
    patch admin_provider_coach_visibility_path(provider), params: { show_coaches: "maybe" }
    assert_redirected_to admin_provider_tab_path(provider, "settings")
    assert flash[:alert].present?
    assert_equal true, provider.reload.show_coaches
  end

  # A3 Task 2: hiding needs the owner's own set of every per-coach sport the academy offers.
  test "update_coach_visibility refuses to hide without the owner's documents" do
    sign_in
    provider = created_provider
    provider.update!(kind: "academy")
    give_sports(provider, :swimming)
    patch admin_provider_coach_visibility_path(provider), params: { show_coaches: "0" }
    assert_redirected_to admin_provider_tab_path(provider, "settings")
    assert_equal "Upload your own documents for Swimming first.", flash[:alert]
    assert_equal true, provider.reload.show_coaches
  end

  test "update_coach_visibility is for academies only" do
    sign_in
    provider = created_provider
    get admin_provider_path(provider)
    assert_not_includes response.body, admin_provider_coach_visibility_path(provider)
    patch admin_provider_coach_visibility_path(provider), params: { show_coaches: "0" }
    assert_match(/academies only/i, flash[:alert])
    assert_equal true, provider.reload.show_coaches
  end

  test "show has the audience card only when editable" do
    sign_in
    provider = created_provider
    get admin_provider_tab_path(provider, "settings")
    assert_includes response.body, "Who is this for"
    assert_includes response.body, admin_provider_audience_path(provider)
    provider.update!(status: "rejected")
    get admin_provider_tab_path(provider, "settings")
    assert_not_includes response.body, admin_provider_audience_path(provider)
    assert_includes response.body, "Mixed"
  end

  test "create stores the people-of-determination tag, defaulting to false" do
    sign_in
    post admin_providers_path, params: { provider: valid_params(people_of_determination: "1") }
    assert_equal true, Provider.order(:created_at).last.people_of_determination
    post admin_providers_path, params: { provider: valid_params(phone: "1001234568", email: "o2@example.com", people_of_determination: "0") }
    assert_equal false, Provider.order(:created_at).last.people_of_determination
    post admin_providers_path, params: { provider: valid_params(phone: "1001234569", email: "o3@example.com") }
    assert_equal false, Provider.order(:created_at).last.people_of_determination
  end

  test "the new form has the people-of-determination checkbox" do
    sign_in
    get admin_new_provider_path(kind: "trainer")
    assert_includes response.body, 'name="provider[people_of_determination]"'
    assert_includes response.body, "Trains people of determination"
  end

  test "update_audience saves the tag with the audience and unticking saves false" do
    sign_in
    provider = created_provider
    patch admin_provider_audience_path(provider), params: { audience: "mixed", people_of_determination: "1" }
    assert_equal "Who this is for: Mixed, Women only, Men only, Kids. Trains people of determination.", flash[:notice]
    assert_equal true, provider.reload.people_of_determination
    patch admin_provider_audience_path(provider), params: { audience: "mixed", people_of_determination: "0" }
    assert_equal "Who this is for: Mixed, Women only, Men only, Kids.", flash[:notice]
    assert_equal false, provider.reload.people_of_determination
    provider.update!(people_of_determination: true)
    patch admin_provider_audience_path(provider), params: { audience: "mixed" }
    assert_equal false, provider.reload.people_of_determination
  end

  test "saving only the tag does not rewrite sessions or say they were updated" do
    sign_in
    provider = created_provider
    patch admin_provider_audience_path(provider), params: { audience: "kids" }
    AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: provider, branch: provider.branches.sole, kind: "group", weekday: 0,
                             start_time: "18:00", end_time: "19:00", capacity: 5, published: true, audience: "mixed")
    rule = provider.availability_rules.sole
    patch admin_provider_audience_path(provider), params: { audience: "kids", people_of_determination: "1" }
    assert_equal "Who this is for: Kids. Trains people of determination.", flash[:notice]
    assert_equal "mixed", rule.reload.audience
    assert_equal true, provider.reload.people_of_determination
  end

  test "show displays the tag as a checkbox and read-only as Yes/No" do
    sign_in
    provider = created_provider
    get admin_provider_tab_path(provider, "settings")
    assert_includes response.body, 'name="people_of_determination"'
    provider.update!(status: "rejected", people_of_determination: true)
    get admin_provider_tab_path(provider, "settings")
    assert_includes response.body, "Trains people of determination: Yes"
    provider.update!(people_of_determination: false)
    get admin_provider_tab_path(provider, "settings")
    assert_includes response.body, "Trains people of determination: No"
  end

  # ---- admin review fixes ----

  # The invites queued meanwhile (notify invite.owner / invite.coach, Task 19), as [phone, kind, place name].
  def capture_texts
    before = OutboxMessage.where(kind: "notify").pluck(:id)
    yield
    OutboxMessage.where(kind: "notify").where.not(id: before).order(:created_at).map(&:payload)
                 .select { _1["type"].start_with?("invite.") }
                 .map { |p| GymUser.find(p.dig("to", "id")).then { [ _1.phone, p["type"] == "invite.owner" ? :owner_ready : :coach_invite, _1.provider.name ] } }
  end

  def png = Rack::Test::UploadedFile.new(StringIO.new("\x89PNG\r\n\x1A\n".b), "image/png", true, original_filename: "id.png")

  test "creating an academy asks for the owner's name and texts the owner" do
    sign_in
    texts = capture_texts do
      post admin_providers_path, params: { provider: {
        kind: "academy", name: "Nile Academy", owner_name: "Hany Fahmy", phone: "1001234567", country: "EG",
        commission: "15", sports: [ "swimming" ], owner_sports: [ "swimming" ], branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }
      } }
    end
    provider = Provider.find_by!(name: "Nile Academy")
    assert_redirected_to admin_provider_path(provider)
    assert_includes flash[:notice], "We sent the owner a WhatsApp message"
    assert_equal "Hany Fahmy", provider.owner.name
    assert_equal [ "+201001234567" ], texts.map(&:first)
  end

  test "a new academy takes its list of sports, and the owner's sports come from it" do
    sign_in
    get admin_new_provider_path(kind: "academy")
    assert_includes response.body, 'name="provider[sports][]"'
    assert_includes response.body, "Martial arts"

    capture_texts do
      post admin_providers_path, params: { provider: {
        kind: "academy", name: "Nile Academy", owner_name: "Hany Fahmy", phone: "1001234567", country: "EG",
        commission: "15", sports: %w[padel swimming], owner_sports: %w[padel], branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }
      } }
    end
    provider = Provider.find_by!(name: "Nile Academy")
    assert_equal %w[swimming padel], provider.sport_keys
    assert_equal %w[padel], provider.owner.sport_keys
  end

  test "a new academy whose owner teaches a sport outside its list is refused" do
    sign_in
    post admin_providers_path, params: { provider: {
      kind: "academy", name: "Nile Academy", owner_name: "Hany Fahmy", phone: "1001234567", country: "EG",
      commission: "15", sports: %w[swimming], owner_sports: %w[padel], branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }
    } }

    assert_response :unprocessable_entity
    assert_includes response.body, "Choose the owner&#39;s sports from the academy&#39;s sports."
    assert_nil Provider.find_by(name: "Nile Academy")
  end

  test "the new academy form has the owner name field; the private coach form doesn't" do
    sign_in
    get admin_new_provider_path(kind: "academy")
    assert_includes response.body, 'name="provider[owner_name]"'
    get admin_new_provider_path(kind: "trainer")
    assert_not_includes response.body, 'name="provider[owner_name]"'
  end

  test "resend invite texts an invited owner and refuses an activated one" do
    sign_in
    provider = created_provider
    texts = capture_texts { post admin_provider_owner_invite_path(provider) }
    assert_equal 1, texts.size
    assert_includes flash[:notice], "We sent the owner a WhatsApp message"

    provider.owner.update!(status: "active")
    texts = capture_texts { post admin_provider_owner_invite_path(provider) }
    assert_empty texts
    assert_equal "The owner has already activated.", flash[:alert]
  end

  test "an activated owner's email can be changed from the page" do
    sign_in
    provider = created_provider
    provider.owner.update!(status: "active")
    get admin_provider_path(provider)
    assert_includes response.body, "Save email"
    patch admin_provider_owner_path(provider), params: { owner: { email: "owner@example.com" } }
    assert_equal "Owner updated.", flash[:notice]
    assert_equal "owner@example.com", provider.owner.reload.email
  end

  test "an approved provider clients can't see yet shows what is missing" do
    sign_in
    provider = created_provider
    get admin_provider_path(provider)
    assert_includes response.body, "data-go-live-warning"
    assert_includes response.body, "an active package and a published weekly slot on an active branch"
    assert_includes response.body, "<dt>Kind</dt><dd>Private coach</dd>"
  end

  test "one under review says the same, as weekly times can wait until after approval" do
    sign_in
    provider = created_provider
    provider.update!(status: "pending_review")
    get admin_provider_path(provider)
    assert_includes response.body, "data-go-live-warning"
    assert_includes response.body, "Approving alone won"
  end

  test "the admin can add a document after creation" do
    sign_in
    provider = created_provider
    before = Dir.glob(File.join(ProviderApp::DocumentStorage.root, "**", "*"))
    post admin_provider_documents_path(provider), params: { document: { kind: "id_front", file: png } }
    assert_equal "ID front added.", flash[:notice]
    doc = provider.documents.sole
    assert_equal "approved", doc.status
  ensure
    (Dir.glob(File.join(ProviderApp::DocumentStorage.root, "**", "*")) - before.to_a).select { File.file?(_1) }.each { File.delete(_1) }
  end

  test "documents of a deactivated provider can't be reviewed" do
    sign_in
    provider = created_provider
    doc = provider.documents.create!(kind: "id_front", file_path: "x", original_filename: "x.png", content_type: "image/png",
                                     byte_size: 1, status: "pending")
    provider.update!(status: "deactivated")
    get admin_provider_path(provider)
    assert_not_includes response.body, "documents/#{doc.id}/approve"
    post admin_approve_provider_document_path(provider, doc)
    assert_includes flash[:alert], "can't be reviewed"
    assert_equal "pending", doc.reload.status
  end

  test "the list shows each provider's kind and filters by it" do
    sign_in
    Provider.create!(name: "Solo Coach", kind: "trainer", status: "approved")
    Provider.create!(name: "Big Academy", kind: "academy", status: "approved")
    get admin_providers_path
    assert_includes response.body, "<th>Kind</th>"
    assert_includes response.body, "Private coach"
    get admin_providers_path(kind: "academy")
    assert_includes response.body, "Big Academy"
    assert_not_includes response.body, "Solo Coach"
  end

  # A4 Task 2: the admin chooses who an academy's timetable belongs to, with the owner's checks.
  test "update_schedule_by saves the choice, refused with a weekly time ahead, academies only" do
    sign_in
    provider = created_provider
    provider.update!(kind: "academy")
    get admin_provider_tab_path(provider, "settings")
    assert_includes response.body, admin_provider_schedule_by_path(provider)
    assert_includes response.body, "One timetable for the whole academy"
    patch admin_provider_schedule_by_path(provider), params: { schedule_by: "academy" }
    assert_redirected_to admin_provider_tab_path(provider, "settings")
    assert_equal "Timetable saved.", flash[:notice]
    assert_equal "academy", provider.reload.schedule_by
    patch admin_provider_schedule_by_path(provider), params: { schedule_by: "x" }
    assert_equal "Choose one of the three timetables.", flash[:alert]
    assert_equal "academy", provider.reload.schedule_by

    branch = Branch.create!(provider: provider, name: "Maadi", status: "active")
    rule = AvailabilityRule.create!(provider: provider, branch: branch, weekday: 1, start_time: "10:00", end_time: "11:00", kind: "group",
                                    capacity: 4, published: true, sport_id: sport_id("swimming"))
    SessionSlot.create!(provider: provider, branch: branch, rule: rule, kind: "group", starts_at: 3.days.from_now, ends_at: 3.days.from_now + 1.hour,
                        capacity: 4, sport_id: sport_id("swimming"))
    patch admin_provider_schedule_by_path(provider), params: { schedule_by: "coach" }
    assert_equal "Remove your weekly times first.", flash[:alert]
    assert_equal "academy", provider.reload.schedule_by

    provider.update!(kind: "trainer")
    patch admin_provider_schedule_by_path(provider), params: { schedule_by: "coach" }
    assert_match(/academies only/i, flash[:alert])
    assert_equal "academy", provider.reload.schedule_by
  end

  # A4 Task 7: the provider page lists the academy's booked sessions ahead with no coach, each with its coach page.
  test "the provider page lists Needs a coach" do
    sign_in
    provider = created_provider
    provider.update!(kind: "academy")
    branch = provider.branches.sole
    waiting = SessionSlot.create!(provider: provider, branch: branch, kind: "group", starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour,
                                  capacity: 4, booked_count: 2, sport_id: sport_id("swimming"))
    # Booked = paid bookings in it (a seat only held while paying is not).
    2.times do |i|
      client = Client.create!(phone: format("+20108877%04d", i), password_hash: "h", full_name: "Nour Ali")
      Booking.create!(client: client, slot: waiting, provider: provider, subscription_id: SecureRandom.uuid, party_size: 1, status: "booked")
    end
    empty = SessionSlot.create!(provider: provider, branch: branch, kind: "group", starts_at: 3.days.from_now, ends_at: 3.days.from_now + 1.hour,
                                capacity: 4, sport_id: sport_id("swimming"))
    get admin_provider_path(provider)
    assert_select "#needs_coach a[href='#{admin_provider_session_coach_path(provider, waiting.id)}']"
    assert_select "#needs_coach a[href='#{admin_provider_session_coach_path(provider, empty.id)}']", 0
    assert_includes css_select("#needs_coach").text, "2 booked"
  end
end
