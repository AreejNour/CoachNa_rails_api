require "test_helper"
require "support/banner_images"

class Admin::CoachApprovalsControllerTest < ActionDispatch::IntegrationTest
  include BannerImages

  setup do
    @admin = AdminUser.create!(name: "Team", email: "t#{SecureRandom.hex(4)}@example.com", password: "secret-pass-1")
    @provider = Provider.create!(kind: "academy", name: "Blue Wave", status: "approved", social_links: { instagram: "@bluewave" })
    @branch = @provider.branches.create!(name: "Pool", status: "active", governorate: "cairo", area: "maadi", pool_features: %w[heated], pool_note: "29 degrees")
    @owner = member("Nour", is_owner: true, coaches: false)
    @swimmer = member("Sara Fathy", sports: %w[swimming])
    @tennis = member("Tarek Hany", sports: %w[tennis])
    @swimmer.coach_branches.create!(branch: @branch)
  end

  def member(name, **attrs) = @provider.gym_users.create!(name: name, phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", approval_status: "waiting", **attrs)
  def sign_in = post("/admin/login", params: { email: @admin.email, password: "secret-pass-1" })

  test "nothing without signing in" do
    get "/admin/coach-approvals"
    assert_redirected_to "/admin/login"
    get "/admin/coach-approvals/#{@swimmer.id}/cards/#{SecureRandom.uuid}"
    assert_redirected_to "/admin/login"
  end

  test "the list has who can be decided on, and apart who misses cards" do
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

  test "from the page: add a card, approve and reject, with the words to fix" do
    sign_in
    get "/admin/coach-approvals/#{@swimmer.id}"
    assert_response :success
    assert_select "button[disabled]", /Approve coach/
    assert_select "a[href='https://www.instagram.com/bluewave']", "@bluewave"

    %w[lifeguard swim_instructor].each { |k| post "/admin/coach-approvals/#{@swimmer.id}/cards", params: { kind: k, file: upload(png(800, 500), type: "image/png") } }
    assert_equal %w[approved approved], @swimmer.coach_cards.pluck(:status)
    get "/admin/coach-approvals/#{@swimmer.id}/cards/#{@swimmer.coach_cards.first.id}"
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
