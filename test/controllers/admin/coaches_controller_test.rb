require "test_helper"

class Admin::CoachesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
  end

  def sign_in
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  def make_coach(name, status, phone, submitted: Time.current)
    Coach.create!(full_name: name, phone: phone, password_hash: "h", status: status,
                  specialties: [ "weight_loss" ], profile_submitted_at: submitted)
  end

  @@client_seq = 0
  def make_client(name)
    @@client_seq += 1
    Client.create!(full_name: name, phone: format("+20199%07d", @@client_seq), password_hash: "h")
  end

  def sub(coach, client, status:, starts_at: Time.current)
    pkg = CoachPackage.create!(coach: coach, name: "Plan", price_piastres: 50_000,
                               duration_days: 30, includes: {})
    Subscription.create!(client: client, coach: coach, package_id: pkg.id, status: status,
                         price_piastres: 50_000, commission_percent: 10, commission_piastres: 5_000,
                         starts_at: starts_at, ends_at: starts_at + 30.days)
  end

  test "index lists coaches of every status by default" do
    sign_in
    make_coach("Pending Pat", "pending_review", "+201000000001")
    make_coach("Approved Amy", "approved", "+201000000002")
    make_coach("Incomplete Ian", "incomplete", "+201000000003")

    get "/admin/coaches"
    assert_response :ok
    assert_includes @response.body, "Pending Pat"
    assert_includes @response.body, "Approved Amy"
    assert_includes @response.body, "Incomplete Ian"
  end

  test "index filters by status param" do
    sign_in
    make_coach("Pending Pat", "pending_review", "+201000000001")
    make_coach("Approved Amy", "approved", "+201000000002")

    get "/admin/coaches", params: { status: "approved" }
    assert_response :ok
    assert_includes @response.body, "Approved Amy"
    assert_not_includes @response.body, "Pending Pat"
  end

  test "index filters by search query across name and phone" do
    sign_in
    make_coach("Pending Pat", "pending_review", "+201000000001")
    make_coach("Approved Amy", "approved", "+201000000002")

    get "/admin/coaches", params: { q: "Amy" }
    assert_response :ok
    assert_includes @response.body, "Approved Amy"
    assert_not_includes @response.body, "Pending Pat"
  end

  test "show renders breadcrumb, header pill and page tabs" do
    sign_in
    coach = make_coach("Sara Coach", "approved", "+201001110001")

    get admin_coach_path(coach)
    assert_response :ok
    doc = Nokogiri::HTML(response.body)
    assert_equal "Coaches › Sara Coach", doc.at_css(".crumbs").text.squish
    assert doc.at_css(".page-head .hstack h1"), "h1 sits in the header stack"
    assert doc.at_css(".page-head .hstack .pill"), "status pill beside the name"
    assert_equal %w[Profile Clients Packages Intake Reviews], doc.css(".page-tabs a.pill").map { |a| a.text.strip }
    assert_nil doc.at_css(".lf")
  end

  test "index shows an empty state when there are no coaches" do
    sign_in
    get "/admin/coaches"
    assert_response :ok
    assert_includes @response.body, "No coaches"
  end

  test "index redirects to login when not signed in" do
    get "/admin/coaches"
    assert_redirected_to "/admin/login"
  end

  def make_document(coach, type, mime)
    coach.coach_documents.create!(type: type, storage_key: "k-#{type}", mime_type: mime, size_bytes: 1)
  end

  test "show displays the coach profile and its documents" do
    sign_in
    coach = make_coach("Pending Pat", "pending_review", "+201000000009")
    coach.update!(bio: "Clinical nutritionist", years_experience: 7)
    make_document(coach, "profile_photo", "image/jpeg")

    get admin_coach_path(coach)
    assert_response :ok
    assert_includes @response.body, "Pending Pat"
    assert_includes @response.body, "Clinical nutritionist"
    assert_includes @response.body, "profile_photo"
  end

  test "document streams the bytes with no-store for a signed-in admin" do
    sign_in
    coach = make_coach("Pending Pat", "pending_review", "+201000000010")
    doc = make_document(coach, "certificate", "application/pdf")

    swap_method(CoachApp::Documents, :download, ->(_doc) { { bytes: "PDFBYTES" } }) do
      get admin_coach_document_path(coach, doc)
    end
    assert_response :ok
    assert_equal "no-store", @response.headers["Cache-Control"]
    assert_equal "PDFBYTES", @response.body
  end

  test "show redirects to login when not signed in" do
    coach = make_coach("Pending Pat", "pending_review", "+201000000011")
    get admin_coach_path(coach)
    assert_redirected_to "/admin/login"
  end

  # ---------------------------------------------------------------------------
  # Decision actions
  # ---------------------------------------------------------------------------

  test "approve sets coach to approved with commission" do
    sign_in
    coach = make_coach("Pending Pat", "pending_review", "+201000000020")
    post admin_approve_coach_path(coach), params: { commission: "15" }
    assert_redirected_to admin_coach_path(coach)
    coach.reload
    assert_equal "approved", coach.status
    assert_equal 15.0, coach.commission_percent
  end

  test "request_changes sets coach to incomplete with rejection_reason" do
    sign_in
    coach = make_coach("Pending Pat", "pending_review", "+201000000021")
    post admin_request_changes_coach_path(coach), params: { reason: "Missing certificate" }
    assert_redirected_to admin_coach_path(coach)
    coach.reload
    assert_equal "incomplete", coach.status
    assert_equal "Missing certificate", coach.rejection_reason
  end

  test "reject sets coach to rejected with rejection_reason" do
    sign_in
    coach = make_coach("Pending Pat", "pending_review", "+201000000022")
    post admin_reject_coach_path(coach), params: { reason: "Does not qualify" }
    assert_redirected_to admin_coach_path(coach)
    coach.reload
    assert_equal "rejected", coach.status
    assert_equal "Does not qualify", coach.rejection_reason
  end

  test "suspend sets approved coach to suspended" do
    sign_in
    coach = make_coach("Approved Amy", "approved", "+201000000023")
    post admin_suspend_coach_path(coach), params: { reason: "Policy violation" }
    assert_redirected_to admin_coach_path(coach)
    coach.reload
    assert_equal "suspended", coach.status
  end

  test "reactivate sets suspended coach to approved" do
    sign_in
    coach = make_coach("Suspended Sam", "suspended", "+201000000024")
    post admin_reactivate_coach_path(coach), params: { reason: "Issue resolved" }
    assert_redirected_to admin_coach_path(coach)
    coach.reload
    assert_equal "approved", coach.status
  end

  test "deactivate sets approved coach to deactivated" do
    sign_in
    coach = make_coach("Approved Amy", "approved", "+201000000025")
    post admin_deactivate_coach_path(coach), params: { reason: "Account closed" }
    assert_redirected_to admin_coach_path(coach)
    coach.reload
    assert_equal "deactivated", coach.status
  end

  test "invalid transition flashes alert and leaves status unchanged" do
    sign_in
    coach = make_coach("Pending Pat", "pending_review", "+201000000026")
    post admin_suspend_coach_path(coach), params: { reason: "Some reason" }
    assert_redirected_to admin_coach_path(coach)
    follow_redirect!
    assert_includes @response.body, "Cannot perform this action"
    coach.reload
    assert_equal "pending_review", coach.status
  end

  test "approve without sign in redirects to login and changes nothing" do
    coach = make_coach("Pending Pat", "pending_review", "+201000000030")
    post admin_approve_coach_path(coach), params: { commission: "15" }
    assert_redirected_to "/admin/login"
    coach.reload
    assert_equal "pending_review", coach.status
  end

  test "request_changes without sign in redirects to login and changes nothing" do
    coach = make_coach("Pending Pat", "pending_review", "+201000000031")
    post admin_request_changes_coach_path(coach), params: { reason: "Missing cert" }
    assert_redirected_to "/admin/login"
    coach.reload
    assert_equal "pending_review", coach.status
  end

  test "reject without sign in redirects to login and changes nothing" do
    coach = make_coach("Pending Pat", "pending_review", "+201000000032")
    post admin_reject_coach_path(coach), params: { reason: "Does not qualify" }
    assert_redirected_to "/admin/login"
    coach.reload
    assert_equal "pending_review", coach.status
  end

  test "suspend without sign in redirects to login and changes nothing" do
    coach = make_coach("Approved Amy", "approved", "+201000000033")
    post admin_suspend_coach_path(coach), params: { reason: "Policy" }
    assert_redirected_to "/admin/login"
    coach.reload
    assert_equal "approved", coach.status
  end

  test "reactivate without sign in redirects to login and changes nothing" do
    coach = make_coach("Suspended Sam", "suspended", "+201000000034")
    post admin_reactivate_coach_path(coach), params: { reason: "Resolved" }
    assert_redirected_to "/admin/login"
    coach.reload
    assert_equal "suspended", coach.status
  end

  test "deactivate without sign in redirects to login and changes nothing" do
    coach = make_coach("Approved Amy", "approved", "+201000000035")
    post admin_deactivate_coach_path(coach), params: { reason: "Closed" }
    assert_redirected_to "/admin/login"
    coach.reload
    assert_equal "approved", coach.status
  end

  # ---------------------------------------------------------------------------
  # View: decision panel shows correct controls per status
  # ---------------------------------------------------------------------------

  test "show for pending_review coach has a page menu with dialogs and no Admin actions card" do
    sign_in
    coach = make_coach("Pending Pat", "pending_review", "+201000000040")
    get admin_coach_path(coach)
    assert_response :ok
    assert_select ".page-head .action-menu" do
      assert_select "button.action-item", text: "Approve"
      assert_select "button.action-item", text: "Request changes"
      assert_select "button.action-item", text: "Reject"
    end
    assert_select "dialog#action-#{coach.id}-approve input[name=commission]"
    assert_select "dialog#action-#{coach.id}-reject textarea[name=reason]"
    assert_select "h2", text: "Admin actions", count: 0
    assert_not_includes @response.body, "Reactivate"
  end

  test "show for approved coach menu offers Suspend and Deactivate but not Approve" do
    sign_in
    coach = make_coach("Active Coach", "approved", "+201000000041")
    get admin_coach_path(coach)
    assert_response :ok
    assert_select ".page-head .action-menu button.action-item", text: "Suspend"
    assert_select ".page-head .action-menu button.action-item", text: "Deactivate"
    assert_select "dialog#action-#{coach.id}-deactivate", text: /This cannot be undone/
    assert_not_includes @response.body, admin_approve_coach_path(coach)
    assert_not_includes @response.body, "Reactivate"
  end

  test "show for rejected coach menu offers only the details edit" do
    sign_in
    coach = make_coach("Rejected Ray", "rejected", "+201000000042")
    get admin_coach_path(coach)
    assert_select ".page-head .action-menu", text: /Edit gender & date of birth/
    assert_select ".page-head .action-menu", text: /No actions for this status/, count: 0
  end

  test "dialog fields have labels associated with inputs" do
    sign_in
    coach = make_coach("Pending Pat", "pending_review", "+201000000043")
    get admin_coach_path(coach)
    assert_select "label[for=action-#{coach.id}-approve-field]"
    assert_select "input#action-#{coach.id}-approve-field"
    assert_select "label[for=action-#{coach.id}-reject-field]"
    assert_select "textarea#action-#{coach.id}-reject-field"
  end

  test "show page uses a single-column detail layout" do
    sign_in
    c = make_coach("Solo Sam", "approved", "+201000000047")
    get admin_coach_path(c)
    assert_response :ok
    assert_select ".detail.single"
  end

  test "index rows each get their own menu with the full path as return_to" do
    sign_in
    a = make_coach("Approved Amy", "approved", "+201000000044")
    b = make_coach("Approved Bob", "approved", "+201000000045")
    r = make_coach("Rejected Ray", "rejected", "+201000000046")
    get admin_coaches_path(status: "approved", q: "Approved")
    assert_response :ok
    assert_select "tbody tr .action-menu", count: 2
    assert_select ".card.table-card"
    assert_select "tbody tr .action-dots[aria-label=?]", "Actions for Approved Amy"
    assert_select "tbody tr .action-dots[aria-label=?]", "Actions for Approved Bob"
    assert_select "dialog#action-#{a.id}-suspend[aria-labelledby=?]", "action-#{a.id}-suspend-title"
    assert_select "h3#action-#{a.id}-suspend-title"
    assert_select "dialog#action-#{a.id}-suspend"
    assert_select "dialog#action-#{b.id}-suspend"
    assert_select "dialog#action-#{a.id}-suspend input[name=return_to][value=?]", request.fullpath
    assert_includes request.fullpath, "status=approved"
    assert_includes request.fullpath, "q=Approved"

    get admin_coaches_path
    assert_select "tr", text: /Rejected Ray/ do
      assert_select ".action-panel .action-item", count: 1, text: /Edit gender & date of birth/
    end
  end

  # ---------------------------------------------------------------------------
  # M3: per-action flash messages
  # ---------------------------------------------------------------------------

  test "approve flashes 'Coach approved.'" do
    sign_in
    coach = make_coach("Pending Pat", "pending_review", "+201000000060")
    post admin_approve_coach_path(coach), params: { commission: "10" }
    assert_redirected_to admin_coach_path(coach)
    follow_redirect!
    assert_includes @response.body, "Coach approved."
  end

  # ---------------------------------------------------------------------------
  # Profile + Clients tabs
  # ---------------------------------------------------------------------------

  test "coach show defaults to the profile tab" do
    sign_in
    coach = make_coach("Approved Amy", "approved", "+201000000070")
    get admin_coach_path(coach)
    assert_response :ok
    assert_includes @response.body, "Application"
  end

  test "clients tab lists only active clients by default, each name linked" do
    sign_in
    coach = make_coach("Approved Amy", "approved", "+201000000071")
    live = make_client("Live Lara"); sub(coach, live, status: "active")
    ended = make_client("Ended Ed"); sub(coach, ended, status: "ended")

    get admin_coach_path(coach, tab: "clients")
    assert_response :ok
    assert_includes @response.body, "Live Lara"
    assert_includes @response.body, admin_client_path(live)
    assert_not_includes @response.body, "Ended Ed"
  end

  test "clients tab filter=all shows every client" do
    sign_in
    coach = make_coach("Approved Amy", "approved", "+201000000072")
    live = make_client("Live Lara"); sub(coach, live, status: "active")
    ended = make_client("Ended Ed"); sub(coach, ended, status: "ended")

    get admin_coach_path(coach, tab: "clients", filter: "all")
    assert_response :ok
    assert_includes @response.body, "Live Lara"
    assert_includes @response.body, "Ended Ed"
  end

  test "clients tab empty state for a coach with no clients" do
    sign_in
    coach = make_coach("Approved Amy", "approved", "+201000000073")
    get admin_coach_path(coach, tab: "clients")
    assert_response :ok
    assert_includes @response.body, "No active clients"
  end

  test "unknown tab falls back to profile" do
    sign_in
    coach = make_coach("Approved Amy", "approved", "+201000000074")
    get admin_coach_path(coach, tab: "bogus")
    assert_response :ok
    assert_includes @response.body, "Application"
  end

  test "out-of-range page does not error" do
    sign_in
    coach = make_coach("Approved Amy", "approved", "+201000000075")
    sub(coach, make_client("Live Lara"), status: "active")
    get admin_coach_path(coach, tab: "clients", page: "999")
    assert_response :ok
  end

  test "action follows a safe return_to" do
    sign_in
    coach = make_coach("Amy", "approved", "+201000000091")
    post admin_suspend_coach_path(coach), params: { reason: "x", return_to: "/admin?status=approved" }
    assert_redirected_to "/admin?status=approved"
  end

  test "action ignores an unsafe return_to" do
    sign_in
    coach = make_coach("Amy", "approved", "+201000000092")
    post admin_suspend_coach_path(coach), params: { reason: "x", return_to: "https://evil.example/x" }
    assert_redirected_to admin_coach_path(coach)
    coach2 = make_coach("Bo", "approved", "+201000000093")
    post admin_suspend_coach_path(coach2), params: { reason: "x", return_to: "//evil.example" }
    assert_redirected_to admin_coach_path(coach2)
  end

  test "failed action flashes alert and returns to return_to" do
    sign_in
    coach = make_coach("Pat", "pending_review", "+201000000094")
    post admin_approve_coach_path(coach), params: { commission: "", return_to: "/admin" }
    assert_redirected_to "/admin"
    assert flash[:alert].present?
  end

  # ── new / create ────────────────────────────────────────────────────────────

  def upload(bytes, type, name)
    Rack::Test::UploadedFile.new(StringIO.new(bytes), type, true, original_filename: name)
  end

  def new_coach_params(overrides = {})
    png = "\x89PNG\r\n\x1A\n".b
    {
      full_name: "Mona Coach", phone: "1001234567", country: "EG", email: "mona@example.com",
      bio: "Ten years.", years_experience: "5", specialties: [ "weight_loss" ],
      profile_photo: upload(png, "image/png", "me.png"),
      national_id_front: upload(png, "image/png", "f.png"),
      national_id_back: upload(png, "image/png", "b.png"),
      commission: "20", gender: "female", date_of_birth: "1990-03-12"
    }.merge(overrides)
  end

  test "index has a New coach link" do
    sign_in
    get "/admin/coaches"
    assert_select "a[href='/admin/coaches/new']", text: /New coach/
  end

  test "new renders the form" do
    sign_in
    get "/admin/coaches/new"
    assert_response :ok
    assert_select "form[enctype='multipart/form-data']"
    assert_select "input[name='coach[full_name]']"
    assert_select "input[name='coach[specialties][]']"
  end

  test "new requires an admin" do
    get "/admin/coaches/new"
    assert_response :redirect
  end

  test "create with valid params redirects to the coach with a flash, also while nutrition is switched off" do
    switch_features(off: %w[nutrition])
    sign_in
    CoachApp::QueuePublisher.adapter = CoachApp::QueuePublisher::TestAdapter.new
    post "/admin/coaches", params: { coach: new_coach_params }

    coach = Coach.find_by!(email: "mona@example.com")
    assert_redirected_to "/admin/coaches/#{coach.id}"
    assert_equal "Coach created and approved. Setup email sent.", flash[:notice]
  ensure
    CoachApp::QueuePublisher.adapter = nil
  end

  test "create with invalid params re-renders with errors and kept values" do
    sign_in
    post "/admin/coaches", params: { coach: new_coach_params(national_id_back: nil, full_name: "Keep Me") }

    assert_response :unprocessable_entity
    assert_includes @response.body, "Keep Me"
    assert_includes @response.body, "mona@example.com"
    assert_includes @response.body, "Choose the files again."
    assert_includes @response.body, "National id back"
    assert_equal 0, Coach.count
  end

  test "send_password_email queues the email and honours return_to" do
    CoachApp::QueuePublisher.adapter = CoachApp::QueuePublisher::TestAdapter.new
    sign_in
    coach = make_coach("Amy", "approved", "+201000000099")
    coach.update!(email: "amy@example.com")
    post "/admin/coaches/#{coach.id}/send-password-email", params: { return_to: "/admin?status=approved" }
    assert_redirected_to "/admin?status=approved"
    assert_equal "Set-password email sent.", flash[:notice]
    payload = OutboxMessage.where(kind: "email").sole.payload
    assert_equal "coach_account_created", payload["template"]
    assert payload["data"]["link"].present?
  ensure
    CoachApp::QueuePublisher.adapter = nil
  end

  test "send_password_email for a coach without email only alerts" do
    sign_in
    coach = make_coach("Amy", "approved", "+201000000098")
    post "/admin/coaches/#{coach.id}/send-password-email"
    assert_redirected_to "/admin/coaches/#{coach.id}"
    assert flash[:alert].present?
    assert_equal 0, OutboxMessage.where(kind: "email").count
  end

  test "send_password_email requires an admin" do
    coach = make_coach("Amy", "approved", "+201000000097")
    post "/admin/coaches/#{coach.id}/send-password-email"
    assert_redirected_to "/admin/login"
  end

  test "create ignores a non-hash coach param" do
    sign_in
    post "/admin/coaches", params: { coach: "foo" }
    assert_response :unprocessable_entity
  end

  test "send_password_email for a rejected coach with email only alerts" do
    sign_in
    coach = make_coach("Rita", "rejected", "+201000000096")
    coach.update!(email: "rita@example.com")
    post "/admin/coaches/#{coach.id}/send-password-email"
    assert flash[:alert].present?
    assert_equal 0, OutboxMessage.where(kind: "email").count
  end

  test "new form has gender and date of birth fields" do
    sign_in
    get "/admin/coaches/new"
    assert_includes @response.body, 'name="coach[gender]"'
    assert_includes @response.body, 'name="coach[date_of_birth]"'
  end

  test "create without gender or date of birth re-renders with errors" do
    sign_in
    post "/admin/coaches", params: { coach: new_coach_params(gender: nil, date_of_birth: nil) }
    assert_response :unprocessable_entity
    assert_includes @response.body, "Gender is required."
    assert_includes @response.body, "Date of birth is required"
    assert_equal 0, Coach.count
  end

  test "create saves gender and date of birth" do
    sign_in
    CoachApp::QueuePublisher.adapter = CoachApp::QueuePublisher::TestAdapter.new
    post "/admin/coaches", params: { coach: new_coach_params }
    coach = Coach.find_by!(email: "mona@example.com")
    assert_equal "female", coach.gender
    assert_equal Date.new(1990, 3, 12), coach.date_of_birth
  ensure
    CoachApp::QueuePublisher.adapter = nil
  end

  test "coach page shows gender and date of birth with age, or Not set" do
    sign_in
    coach = make_coach("Gina", "approved", "+201000000071")
    get "/admin/coaches/#{coach.id}"
    assert_includes @response.body, "Not set"
    coach.update!(gender: "female", date_of_birth: Date.new(1990, 3, 12))
    get "/admin/coaches/#{coach.id}"
    assert_includes @response.body, "Female"
    assert_includes @response.body, "12 Mar 1990 (#{coach.age})"
  end

  test "index has a Gender column" do
    sign_in
    make_coach("Gina", "approved", "+201000000072").update!(gender: "female")
    get "/admin/coaches"
    assert_includes @response.body, "<th>Gender</th>"
    assert_includes @response.body, "<td>Female</td>"
  end

  test "an approved coach's menu offers a pre-filled gender and date of birth dialog" do
    sign_in
    coach = make_coach("Gina", "approved", "+201000000073")
    coach.update!(gender: "male", date_of_birth: Date.new(1990, 3, 12))
    get "/admin/coaches/#{coach.id}"
    assert_includes @response.body, "Edit gender &amp; date of birth"
    assert_includes @response.body, 'value="1990-03-12"'
    assert_match(/<option selected="selected" value="male">Male<\/option>/, @response.body)
  end

  test "details saves valid values and honours return_to" do
    sign_in
    coach = make_coach("Gina", "approved", "+201000000074")
    post "/admin/coaches/#{coach.id}/details", params: { gender: "female", date_of_birth: "1990-03-12", return_to: "/admin?status=approved" }
    assert_redirected_to "/admin?status=approved"
    assert_equal "Coach details saved.", flash[:notice]
    assert_equal ["female", Date.new(1990, 3, 12)], coach.reload.then { [ _1.gender, _1.date_of_birth ] }
  end

  test "details refuses an age of 17, a bad gender and a bad date" do
    sign_in
    coach = make_coach("Gina", "approved", "+201000000075")
    [ { gender: "female", date_of_birth: 17.years.ago.to_date.to_s }, { gender: "x", date_of_birth: "1990-03-12" },
      { gender: "male", date_of_birth: "nope" }, { gender: "", date_of_birth: "" } ].each do |attrs|
      post "/admin/coaches/#{coach.id}/details", params: attrs
      assert flash[:alert].present?, attrs.inspect
      assert_nil coach.reload.gender
      assert_nil coach.date_of_birth
    end
  end

  # ---------------------------------------------------------------------------
  # Document needs replacement
  # ---------------------------------------------------------------------------

  test "show lists each document's review status and a needs-replacement form" do
    sign_in
    coach = make_coach("Approved Amy", "approved", "+201000000060")
    doc = make_document(coach, "national_id_front", "image/jpeg")
    doc.update!(review_status: "needs_replacement", review_note: "Too blurry to read")

    get admin_coach_path(coach)
    assert_response :ok
    assert_includes @response.body, "Needs replacement"
    assert_includes @response.body, "Too blurry to read"
    assert_includes @response.body, admin_needs_replacement_coach_document_path(coach, doc)
  end

  test "needs replacement sets the status and note and always pushes the coach" do
    sign_in
    coach = make_coach("Approved Amy", "approved", "+201000000061")
    doc = make_document(coach, "national_id_front", "image/jpeg")

    post admin_needs_replacement_coach_document_path(coach, doc), params: { note: "  Too blurry to read  " }

    assert_redirected_to admin_coach_path(coach)
    doc.reload
    assert_equal "needs_replacement", doc.review_status
    assert_equal "Too blurry to read", doc.review_note
    assert_not_nil doc.reviewed_at
    push = OutboxMessage.find_by!(kind: "push").payload
    assert_equal({
      "recipient" => { "type" => "coach", "id" => coach.id },
      "title" => { "ar" => "مستند يحتاج إلى استبدال", "en" => "A document needs replacing" },
      "body" => { "ar" => "افتح التطبيق لمعرفة المستند والسبب.", "en" => "Open the app to see which one and why." },
      "data" => { "screen" => "coach_documents" },
      "notificationId" => Notification.find_by!(recipient_id: coach.id, type: "document_rejected").id
    }, push)
    assert_equal "approved", coach.reload.status
  end

  test "needs replacement without a note flashes an alert and changes nothing" do
    sign_in
    coach = make_coach("Approved Amy", "approved", "+201000000062")
    doc = make_document(coach, "certificate", "image/jpeg")

    post admin_needs_replacement_coach_document_path(coach, doc), params: { note: "   " }

    assert_redirected_to admin_coach_path(coach)
    follow_redirect!
    assert_includes @response.body, "Write a note"
    assert_equal "in_review", doc.reload.review_status
    assert_equal 0, OutboxMessage.count
  end

  test "needs replacement for another coach's document is 404 and changes nothing" do
    sign_in
    coach = make_coach("Approved Amy", "approved", "+201000000063")
    other = make_coach("Other Olga", "approved", "+201000000064")
    doc = make_document(other, "certificate", "image/jpeg")

    post admin_needs_replacement_coach_document_path(coach, doc), params: { note: "Blurry" }

    assert_response :not_found
    assert_equal "in_review", doc.reload.review_status
  end

  test "show offers an approve action per document" do
    sign_in
    coach = make_coach("Approved Amy", "approved", "+201000000066")
    doc = make_document(coach, "certificate", "image/jpeg")

    get admin_coach_path(coach)
    assert_includes @response.body, admin_approve_coach_document_path(coach, doc)
  end

  test "approve document sets approved and reviewed_at, clears the note, sends no push, keeps the coach" do
    sign_in
    coach = make_coach("Approved Amy", "approved", "+201000000067")
    doc = make_document(coach, "national_id_front", "image/jpeg")
    doc.update!(review_status: "needs_replacement", review_note: "Blurry", reviewed_at: 2.days.ago)
    other = make_document(coach, "certificate", "image/jpeg")

    post admin_approve_coach_document_path(coach, doc)

    assert_redirected_to admin_coach_path(coach)
    doc.reload
    assert_equal "approved", doc.review_status
    assert_nil doc.review_note
    assert_in_delta Time.current, doc.reviewed_at, 5
    assert_equal "in_review", other.reload.review_status
    assert_equal 0, OutboxMessage.count
    assert_equal "approved", coach.reload.status
  end

  test "approve document for another coach's document is 404 and changes nothing" do
    sign_in
    coach = make_coach("Approved Amy", "approved", "+201000000068")
    other = make_coach("Other Olga", "approved", "+201000000069")
    doc = make_document(other, "certificate", "image/jpeg")

    post admin_approve_coach_document_path(coach, doc)

    assert_response :not_found
    assert_equal "in_review", doc.reload.review_status
  end

  test "approve document without sign in redirects to login and changes nothing" do
    coach = make_coach("Approved Amy", "approved", "+201000000070")
    doc = make_document(coach, "certificate", "image/jpeg")

    post admin_approve_coach_document_path(coach, doc)

    assert_redirected_to "/admin/login"
    assert_equal "in_review", doc.reload.review_status
  end

  test "needs replacement without sign in redirects to login and changes nothing" do
    coach = make_coach("Approved Amy", "approved", "+201000000065")
    doc = make_document(coach, "certificate", "image/jpeg")

    post admin_needs_replacement_coach_document_path(coach, doc), params: { note: "Blurry" }

    assert_redirected_to "/admin/login"
    assert_equal "in_review", doc.reload.review_status
  end

  test "edit profile saves the coach's profile" do
    sign_in
    coach = make_coach("Mona Coach", "approved", "+201001234567")
    coach.update!(email: "mona@example.com", bio: "Bio", years_experience: 2)
    get admin_edit_coach_path(coach)
    assert_response :success
    assert_includes response.body, 'value="1001234567"'

    patch admin_coach_path(coach), params: { coach: {
      full_name: "Mona Ali", phone: "1001234567", country: "EG", email: "mona@example.com", bio: "New bio",
      years_experience: "4", specialties: [ "weight_loss" ]
    } }
    assert_redirected_to admin_coach_path(coach)
    assert_equal "Mona Ali", coach.reload.full_name
  end

  test "edit profile shows errors and refuses a provider's phone" do
    sign_in
    coach = make_coach("Mona Coach", "approved", "+201001234567")
    provider = Provider.create!(name: "Captain", kind: "trainer", status: "approved")
    GymUser.create!(provider: provider, name: "Captain", phone: "+201006660000", password_hash: "h", is_owner: true)
    patch admin_coach_path(coach), params: { coach: {
      full_name: "Mona", phone: "1006660000", country: "EG", email: "m@example.com", bio: "B",
      years_experience: "4", specialties: [ "weight_loss" ]
    } }
    assert_response :unprocessable_entity
    assert_includes response.body, "Phone already registered."
    assert_equal "+201001234567", coach.reload.phone
  end

  test "an incomplete coach has no edit profile" do
    sign_in
    coach = make_coach("New", "incomplete", "+201001234568")
    get admin_coach_path(coach)
    assert_not_includes response.body, "Edit profile"
    get admin_edit_coach_path(coach)
    assert_redirected_to admin_coach_path(coach)
  end

  test "creating a coach with a private coach's phone is refused" do
    sign_in
    provider = Provider.create!(name: "Captain", kind: "trainer", status: "approved")
    GymUser.create!(provider: provider, name: "Captain", phone: "+201001112222", password_hash: "h", is_owner: true)
    png = Rack::Test::UploadedFile.new(StringIO.new("\x89PNG\r\n\x1A\n".b), "image/png", true, original_filename: "p.png")
    post admin_coaches_path, params: { coach: {
      full_name: "Mona Coach", phone: "1001112222", country: "EG", email: "dup@example.com", bio: "Bio.", years_experience: "5",
      specialties: [ "weight_loss" ], gender: "female", date_of_birth: "1990-03-12", commission: "20",
      profile_photo: png, national_id_front: png, national_id_back: png
    } }
    assert_response :unprocessable_entity
    assert_includes response.body, "Phone already registered."
    assert_nil Coach.find_by(phone: "+201001112222")
  end
end
