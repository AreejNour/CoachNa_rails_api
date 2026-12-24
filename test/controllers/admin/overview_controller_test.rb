require "test_helper"

class Admin::OverviewControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
  end

  def sign_in
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  @@seq = 0
  def uniq_phone
    @@seq += 1
    format("+20166%07d", @@seq)
  end

  def make_coach(name, status)
    Coach.create!(full_name: name, phone: uniq_phone, password_hash: "h", status: status,
                  specialties: [ "weight_loss" ], profile_submitted_at: 2.days.ago)
  end

  test "requires a session" do
    get "/admin"
    assert_redirected_to "/admin/login"
  end

  test "login lands on the overview" do
    sign_in
    assert_redirected_to "/admin"
    follow_redirect!
    assert_select "h2", text: "Needs attention"
  end

  test "an empty panel shows zeros and empty states" do
    sign_in
    get "/admin"
    assert_response :ok
    assert_includes @response.body, "Nothing needs attention"
    assert_select ".ov-att a", count: 0
    assert_select ".ov-att .ov-clear .go", text: "All clear"
    assert_select ".ov-att .ov-clear .h", /Providers to review.*nothing waiting/
    assert_includes @response.body, "No open tickets."
    assert_includes @response.body, "Nobody is waiting."
    assert_select "h2", text: "This month"
    assert_includes @response.body, "EGP 0.00"
  end

  test "attention cards show counts and link to each filtered list" do
    sign_in
    make_coach("Pending Pat", "pending_review")
    make_coach("Pending Poe", "pending_review")
    Provider.create!(name: "Iron Gym", kind: "gym", status: "pending_review", profile_submitted_at: 1.day.ago)
    coach = make_coach("Approved Amy", "approved")
    client = Client.create!(full_name: "Layla", phone: uniq_phone, password_hash: "h")
    CoachReview.create!(coach: coach, client: client, rating: 5, status: "pending", body: "Great")
    SupportTicket.create!(opener_type: "client", opener_id: client.id, topic: "payment", subject: "Refund please",
                          status: "open", last_activity_at: 2.hours.ago)

    get "/admin"
    assert_response :ok
    assert_includes @response.body, "5 items need attention"
    assert_select ".ov-att a[href=?] .num", "/admin/coaches?status=pending_review", text: "2"
    assert_select ".ov-att a[href=?] .num", "/admin/providers?status=pending_review", text: "1"
    assert_select ".ov-att a[href=?] .num", "/admin/reviews", text: "1"
    assert_select ".ov-att a[href=?] .num", "/admin/support", text: "1"
  end

  test "latest tickets link to their page and waiting rows link to the record" do
    sign_in
    client = Client.create!(full_name: "Layla", phone: uniq_phone, password_hash: "h")
    ticket = SupportTicket.create!(opener_type: "client", opener_id: client.id, topic: "payment",
                                   subject: "Refund please", status: "open", last_activity_at: 2.hours.ago)
    coach = make_coach("Sara Hassan", "pending_review")
    gym = Provider.create!(name: "Iron Gym", kind: "gym", status: "pending_review", profile_submitted_at: 1.day.ago)

    get "/admin"
    assert_select "a[href=?]", "/admin/support/#{ticket.id}", text: /Refund please/
    assert_select "a[href=?]", "/admin/support/#{ticket.id}", text: /Layla · Payment & refunds/
    assert_select "a[href=?]", "/admin/coaches/#{coach.id}", text: /Sara Hassan/
    assert_select "a[href=?]", "/admin/providers/#{gym.id}", text: /Iron Gym/
  end

  test "the coaches list lives at /admin/coaches" do
    sign_in
    make_coach("Approved Amy", "approved")
    get "/admin/coaches"
    assert_response :ok
    assert_includes @response.body, "Approved Amy"
    assert_select "form.lf-search[action=?]", "/admin/coaches"
  end

  test "the chart has one bar per day, the period chips switch it, and Today counts today's sessions" do
    sign_in
    get "/admin"
    now = Time.current.in_time_zone(PromoCode::TIME_ZONE)
    assert_select ".ov-bars .ov-bar-wrap", now.day
    assert_select ".ov-period a.on[aria-current=page]", "This month"
    assert_select ".ov-today-tiles b", count: 3
    get "/admin", params: { period: "week" }
    assert_select ".ov-bars .ov-bar-wrap", 7
    assert_select ".ov-period a.on", "7 days"
  end
end
