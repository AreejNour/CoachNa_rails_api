require "test_helper"
require "support/documents_mark"
require "support/trips"
require "support/sport_documents"

class Admin::CoachApprovalsControllerTest < ActionDispatch::IntegrationTest
  include SportDocuments

  include DocumentsMark
  include Trips

  setup do
    @admin = AdminUser.create!(name: "Team", email: "t#{SecureRandom.hex(4)}@example.com", password: "secret-pass-1")
    @provider = Provider.create!(kind: "academy", name: "Blue Wave", status: "approved", social_links: { instagram: "@bluewave" })
    @provider.sport_ids = %w[swimming padel tennis].map { sport_id(_1) }
    @branch = @provider.branches.create!(name: "Pool", status: "active", governorate: "cairo", area: "maadi", pool_features: %w[heated], pool_note: "29 degrees")
    @owner = member("Nour", is_owner: true, coaches: false)
    @swimmer = member("Sara Fathy", sports: %w[swimming])
    @tennis = member("Tarek Hany", sports: %w[tennis])
    @swimmer.coach_branches.create!(branch: @branch)
  end

  def member(name, sports: [], **attrs)
    @provider.gym_users.create!(name: name, phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", approval_status: "waiting", **attrs)
             .tap { _1.sport_ids = sports.map { |key| sport_id(key) } }
  end
  def sign_in = post("/admin/login", params: { email: @admin.email, password: "secret-pass-1" })

  test "nothing without signing in" do
    get "/admin/coach-approvals"
    assert_redirected_to "/admin/login"
    get "/admin/coach-approvals/#{@swimmer.id}/files/#{SecureRandom.uuid}"
    assert_redirected_to "/admin/login"
  end

  # A3: the team reviews each new coach without waiting for documents: every waiting coach is on the list.
  test "the list has every waiting coach, documents or not" do
    sign_in
    get "/admin/coach-approvals"
    assert_response :success
    assert_select "td.name", /Tarek Hany/
    assert_select "td.name", /Sara Fathy/
    get "/admin/coach-approvals", params: { tab: "all" }
    assert_select "td.name", 2
  end

  test "sports are named from the sports table, in its order, on the list and on the coach's page" do
    @tennis.sport_ids = [ sport_id("tennis"), sport_id("padel") ]
    Sport.where(key: "tennis").update_all(name_en: "Lawn tennis")
    sign_in
    get "/admin/coach-approvals", params: { tab: "all" }
    assert_equal [ "Padel", "Lawn tennis" ], css_select("tr[data-href='/admin/coach-approvals/#{@tennis.id}'] td.sports .sport-chip").map(&:text)
    assert_select "td.sports .sport-chip", "Swimming"
    get "/admin/coach-approvals/#{@tennis.id}"
    assert_equal [ "Padel", "Lawn tennis" ], css_select(".appr-head .sport-chip").map(&:text)
    get "/admin/coach-approvals/#{@swimmer.id}"
    assert_select "h3", "Swimming"
  end

  # Look of the list (board AApprovals): initials, the academy, the documents state and how long they wait.
  test "the list shows each coach with initials, the academy, the documents and the days waiting" do
    sign_in
    get "/admin/coach-approvals", params: { tab: "all" }
    assert_select ".appr-note", /Oldest first/
    assert_select "tr[data-href='/admin/coach-approvals/#{@swimmer.id}']" do
      assert_select "td.name .who-cell .ov-ini", "SF"
      assert_select "td.name small", "Academy coach"
      assert_select "td.academy", /Blue Wave/
      assert_select "td.docs .pill", /Documents missing/
      assert_select "td.waiting small", /Today|days?/
      assert_select "a.btn.soft[href=?]", "/admin/coach-approvals/#{@swimmer.id}", /Open/
    end
    assert_select "tr[data-href='/admin/coach-approvals/#{@tennis.id}']" do
      assert_select "td.docs .pill", /Ready to check/
      assert_select "a.btn.primary", /Review/
    end
  end

  # Look of the coach's page (board AApproval): a header, one card per document, the decision at the side.
  test "the coach's page has a header, a card per document and the decision at the side" do
    sign_in
    get "/admin/coach-approvals/#{@swimmer.id}"
    assert_select ".appr-head .record-avatar", "SF"
    assert_select ".appr-head h1", /Sara Fathy/
    assert_select ".appr-cols .appr-main .doc-card", 2
    assert_select ".appr-cols .appr-side" do
      assert_select ".appr-progress", /0 of 2/
      assert_select "button", /Approve coach/
      assert_select "textarea[name=reason]"
    end
  end

  test "an academy coach is asked only for the documents of their own sports, not of the academy's other ones" do
    sport_document("Padel licence", sport: "padel")
    assert_equal [ "Lifeguard card", "Swim instructor card" ], documents_of(@swimmer).entries.map { _1.document.name_en }
    assert_empty documents_of(@tennis).entries
    @tennis.sport_ids = [ sport_id("padel") ]
    assert_equal [ "Padel licence" ], documents_of(@tennis.reload).entries.map { _1.document.name_en }
  end

  test "from the page: add a file, approve and reject, with the words to fix" do
    sign_in
    get "/admin/coach-approvals/#{@swimmer.id}"
    assert_response :success
    assert_select "button[disabled]", count: 0
    assert_select "button", /Approve coach/
    assert_select "a[href='https://www.instagram.com/bluewave']", "@bluewave"

    [ swimming, swimming("Swim instructor card") ].each { |document| post "/admin/coach-approvals/#{@swimmer.id}/documents/#{document.id}/file", params: { file: photo } }
    assert_equal %w[approved approved], @swimmer.sport_document_files.pluck(:status)
    get "/admin/coach-approvals/#{@swimmer.id}/files/#{@swimmer.sport_document_files.first.id}"
    assert_equal "image/png", response.media_type
    post "/admin/coach-approvals/#{@swimmer.id}/approve"
    assert_equal "approved", @swimmer.reload.approval_status
    assert_equal @admin.id, @swimmer.approval_decided_by

    post "/admin/coach-approvals/#{@tennis.id}/reject", params: { reason: " " }
    assert_equal "waiting", @tennis.reload.approval_status
    post "/admin/coach-approvals/#{@tennis.id}/reject", params: { reason: "Full name please" }
    assert_equal [ "rejected", "Full name please" ], [ @tennis.reload.approval_status, @tennis.approval_reason ]
    get "/admin/coach-approvals/#{@tennis.id}"
    assert_select ".flash", /Full name please/
  end

  test "a file on the page: approve it, or say what is wrong; a PDF is a link; each button carries the version" do
    papers = sport_document("First aid", sport: "swimming")
    waiting, paper = sport_file(@swimmer, swimming), sport_file(@swimmer, papers, file_mime: "application/pdf", original_filename: "aid.pdf")
    sign_in
    get "/admin/coach-approvals/#{@swimmer.id}"
    assert_select "a", /Open aid.pdf/
    version = ->(file, word) { css_select("form[action$='/files/#{file.id}/#{word}'] input[name=version]").first["value"] }
    approve, reject = version.(waiting, "approve"), version.(paper, "reject")
    post "/admin/coach-approvals/#{@swimmer.id}/files/#{waiting.id}/approve", params: { version: approve }
    assert_equal "approved", waiting.reload.status
    post "/admin/coach-approvals/#{@swimmer.id}/files/#{waiting.id}/approve", params: { version: approve }
    assert_match(/already/, flash[:alert])
    post "/admin/coach-approvals/#{@swimmer.id}/files/#{paper.id}/reject", params: { version: reject, reason: "Expired" }
    assert_equal [ "rejected", "Expired" ], [ paper.reload.status, paper.rejection_reason ]
    get "/admin/coach-approvals/#{@swimmer.id}"
    assert_select "textarea[name=reason]", /First aid: Expired/
    assert_select "button", /Take back approval/
    post "/admin/coach-approvals/#{@swimmer.id}/documents/#{swimming.id}/file", params: { file: pdf }
    assert_match(/must be a photo/, flash[:alert])
  end

  test "the academy's page has the count, the links and the pool; its branch form asks about the pool" do
    @tennis.update!(approval_status: "approved")
    sign_in
    get "/admin/providers/#{@provider.id}/coaches"
    assert_response :success
    assert_select "h2", /1 of 2 approved/
    get "/admin/providers/#{@provider.id}/branches"
    assert_select ".branch-table small", /Heated · 29 degrees/
    get "/admin/providers/#{@provider.id}/branches/#{@branch.id}/edit"
    assert_select "input[name='branch[pool_features][]'][value=heated][checked]"
    patch "/admin/providers/#{@provider.id}/branches/#{@branch.id}", params: { branch: { name: "Pool", governorate: "cairo", area: "maadi", session_minutes: "60", pool_features: [ "", "children" ], pool_note: "" } }
    assert_equal [ %w[children], nil ], [ @branch.reload.pool_features, @branch.pool_note ]
  end

  # A3 Task 3, path 4: rejecting the academy's only holder of a set closes the sport for every coach.
  test "rejecting only holder closes sport" do
    holder = member("Omar Adel", sports: %w[swimming])
    swim_set!(holder)
    refresh_mark!(@provider.id)
    assert takes_clients_sql(@provider.id, @swimmer.id, sport_id("swimming"))
    Admin::CoachApprovalDecision.reject!(coach: GymUser.find(holder.id), admin: @admin, reason: "Not a swimming coach")
    assert_not swim_mark(@provider)
    assert_not takes_clients_sql(@provider.id, @swimmer.id, sport_id("swimming"))
  end

  # A3 Task 6: approval without documents; rejecting a coach with booked sessions; the waiting count (W2).
  test "the admin approves a coach with no documents" do
    sign_in
    get "/admin/coach-approvals/#{@swimmer.id}"
    assert_select "button[disabled]", count: 0
    assert_select "li", /Swimming: waiting for one approved set/
    post "/admin/coach-approvals/#{@swimmer.id}/approve"
    assert_redirected_to "/admin/coach-approvals/#{@swimmer.id}"
    assert_equal [ "approved", 0 ], [ @swimmer.reload.approval_status, @swimmer.sport_document_files.count ]
  end

  test "the academy's set per sport is shown on the coach's page" do
    holder = member("Omar Adel", sports: %w[swimming])
    swim_set!(holder)
    refresh_mark!(@provider.id)
    sign_in
    get "/admin/coach-approvals/#{@swimmer.id}"
    assert_select "li", /Swimming: open to clients/
  end

  # A4 Task 8: their booked sessions lose the coach and show in Needs a coach; the empty one keeps them.
  test "rejecting a coach with booked sessions tells the owner which, and the sessions lose the coach" do
    slots = [ 3, 5 ].map do |days|
      at = days.days.from_now.change(hour: 17)
      SessionSlot.create!(provider: @provider, branch: @branch, coach_id: @swimmer.id, kind: "group", starts_at: at, ends_at: at + 1.hour, capacity: 8, booked_count: 1,
                          sport_id: sport_id("swimming"))
    end
    SessionSlot.create!(provider: @provider, branch: @branch, coach_id: @swimmer.id, kind: "group", starts_at: 4.days.from_now, ends_at: 4.days.from_now + 1.hour, capacity: 8,
                        sport_id: sport_id("swimming")) # nobody booked: not listed
    sign_in
    get "/admin/coach-approvals/#{@swimmer.id}"
    assert_includes response.body, "Their booked sessions lose the coach and show in Needs a coach: the owner is told to choose someone else."
    Admin::CoachApprovalDecision.reject!(coach: @swimmer, admin: @admin, reason: "Wrong person")
    told = OutboxMessage.where(kind: "notify").where("payload->>'type' = 'academy_coach.rejected'").sole.payload
    reason = told.dig("facts", "reason")
    assert reason.start_with?("Wrong person")
    slots.each { assert_includes reason, _1.starts_at.in_time_zone(PromoCode::TIME_ZONE).strftime("%a %-d %b, %H:%M") }
    assert_equal [ nil ] * 2, slots.map { _1.reload.coach_id }
  end

  test "the waiting badge counts every waiting academy coach and approved ones with a waiting file of a sport they teach, in one query" do
    approved = member("Omar Adel", sports: %w[swimming], approval_status: "approved") # gets both cards approved (test_helper)
    approved.sport_document_files.first.update_columns(status: "waiting") # a renewal waiting for the team
    padel = sport_document("Padel licence", sport: "padel")
    other = member("Hala Samir", sports: %w[swimming], approval_status: "approved")
    sport_file(other, padel, "waiting") # not a sport she teaches: not counted
    count = nil
    assert_equal 1, trips { count = Admin::CoachApprovalQueue.count }.size
    assert_equal 3, count
    sign_in
    get "/admin/coach-approvals"
    assert_select "td.name", count
  end

  # Review C1 (owner's decision 2026-12-23: the owner who holds a set coaches): the coaching owner's set goes through the team's
  # list and badge like any coach's; approved, swimming opens, also with coaches hidden.
  test "a coaching owner uploads swimming's set, is in the list and the badge, and the team's approval opens swimming" do
    @owner.update_columns(coaches: true, approval_status: "approved")
    auth = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
    [ swimming, swimming("Swim instructor card") ].each do |document|
      post "/provider/coaches/#{@owner.id}/sport-documents/#{document.id}/file", params: { file: photo }, headers: auth
      assert_response :created
    end
    assert_equal 3, Admin::CoachApprovalQueue.count, "Sara, Tarek and the owner's files"
    sign_in
    get "/admin/coach-approvals"
    assert_select "td.name", /Nour/
    @owner.sport_document_files.order(:created_at).each do |file|
      version = SportDocumentFile.where(id: file.id).pick(Arel.sql("xmin::text"))
      post "/admin/coach-approvals/#{@owner.id}/files/#{file.id}/approve", params: { version: version }
    end
    assert_equal %w[approved approved], @owner.sport_document_files.pluck(:status)
    ProviderApp::CoachVisibilityWriter.save!(provider_id: @provider.id, version: Provider.where(id: @provider.id).pick(Arel.sql("xmin::text")), show: false)
    assert swim_mark(@provider)
    assert takes_clients_sql(@provider.id, @swimmer.id, sport_id("swimming"))
  end

  # Review I4: the badge and the Waiting tab agree for an owner's file of a sport the academy offers that the owner doesn't teach.
  test "the badge counts a coaching owner's new file of an offered sport they don't teach, as the Waiting tab does" do
    @owner.update_columns(coaches: true, approval_status: "approved")
    give_sports(@owner, :tennis)
    sport_file(@owner, swimming, "waiting")
    sign_in
    get "/admin/coach-approvals"
    assert_select "td.name", /Nour/
    assert_equal css_select("td.name").size, Admin::CoachApprovalQueue.count
  end
end
