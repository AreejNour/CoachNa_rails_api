require "test_helper"
require "support/sport_documents"

class Admin::CoachApprovalsControllerTest < ActionDispatch::IntegrationTest
  include SportDocuments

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

  test "the list has who can be decided on, and apart who misses documents" do
    sign_in
    get "/admin/coach-approvals"
    assert_response :success
    assert_select "td.name", /Tarek Hany/
    assert_select "td.name", text: /Sara Fathy/, count: 0
    get "/admin/coach-approvals", params: { tab: "missing" }
    assert_select "td.name", /Sara Fathy/
    get "/admin/coach-approvals", params: { tab: "all" }
    assert_select "td.name", 2
  end

  test "sports are named from the sports table, in its order, on the list and on the coach's page" do
    @tennis.sport_ids = [ sport_id("tennis"), sport_id("padel") ]
    Sport.where(key: "tennis").update_all(name_en: "Lawn tennis")
    sign_in
    get "/admin/coach-approvals", params: { tab: "all" }
    assert_select "td", "Padel, Lawn tennis"
    assert_select "td", "Swimming"
    get "/admin/coach-approvals/#{@tennis.id}"
    assert_select "dd", "Padel, Lawn tennis"
    get "/admin/coach-approvals/#{@swimmer.id}"
    assert_select "h3", "Swimming"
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
    assert_select "button[disabled]", /Approve coach/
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
    get "/admin/providers/#{@provider.id}"
    assert_response :success
    assert_select "h2", /1 of 2 approved/
    assert_select "dd", /Heated · 29 degrees/
    get "/admin/providers/#{@provider.id}/branches/#{@branch.id}/edit"
    assert_select "input[name='branch[pool_features][]'][value=heated][checked]"
    patch "/admin/providers/#{@provider.id}/branches/#{@branch.id}", params: { branch: { name: "Pool", governorate: "cairo", area: "maadi", session_minutes: "60", pool_features: [ "", "covered" ], pool_note: "" } }
    assert_equal [ %w[covered], nil ], [ @branch.reload.pool_features, @branch.pool_note ]
  end
end
