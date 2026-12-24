require "test_helper"

class Admin::LayoutTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  @@seq = 0
  def uniq_phone
    @@seq += 1
    format("+20155%07d", @@seq)
  end

  def make_coach(name, status)
    Coach.create!(full_name: name, phone: uniq_phone, password_hash: "h", status: status,
                  specialties: [ "weight_loss" ], profile_submitted_at: Time.current)
  end

  test "the sidebar groups links under People, Activity, Money and App with Overview first" do
    get "/admin/clients"
    assert_select "nav.side .grp", count: 4
    assert_equal %w[People Activity Money App], css_select("nav.side .grp").map { |g| g.text.strip }
    assert_select "nav.side a:first-of-type[href=?]", "/admin", text: /Overview/
    %w[/admin/coaches /admin/providers /admin/clients /admin/bookings /admin/provider-chats /admin/provider-reviews
       /admin/support /admin/money /admin/promo-codes /admin/home-banners].each do |href|
      assert_select "nav.side a[href=?] svg use", href
    end
  end

  test "the sidebar uses SVG icons and the brand the Tamareeno logo, no emoji" do
    get "/admin"
    aside = css_select("aside").first.to_html
    assert_no_match(/[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}]/, aside)
    assert_select "aside .brand img[src='/logo-tile.svg']"
    assert_select "link[rel=icon][href='/logo-tile.svg']"
    assert_select "svg symbol", minimum: 10
  end

  test "badges show queue counts above zero and hide at zero" do
    get "/admin/clients"
    assert_select "nav.side .nav-count", count: 0

    make_coach("Pending Pat", "pending_review")
    make_coach("Pending Poe", "pending_review")
    Provider.create!(name: "Iron Gym", kind: "gym", status: "pending_review")
    coach = make_coach("Amy", "approved")
    client = Client.create!(full_name: "Layla", phone: uniq_phone, password_hash: "h")
    CoachReview.create!(coach: coach, client: client, rating: 5, status: "pending", body: "Great")
    SupportTicket.create!(opener_type: "client", opener_id: client.id, topic: "app", subject: "Help",
                          status: "open", last_activity_at: Time.current)

    get "/admin/clients"
    assert_select "nav.side a[href='/admin/coaches'] .nav-count", text: "2"
    assert_select "nav.side a[href='/admin/providers'] .nav-count", text: "1"
    assert_select "nav.side a[href='/admin/support'] .nav-count", text: "1"
    assert_select "nav.side a[href='/admin/clients'] .nav-count", count: 0
  end

  test "the current section's link is active, including nested pages" do
    coach = make_coach("Amy", "approved")
    get "/admin/coaches/#{coach.id}/packages/new"
    assert_select "nav.side a.active[href='/admin/coaches']"
    assert_select "nav.side a.active[aria-current=page]", count: 1
  end

  test "page titles fall back to the nav section" do
    get "/admin/support"
    assert_select "title", text: "Support · Tamareeno Admin"
    get "/admin/promo-codes"
    assert_select "title", text: "Promo codes · Tamareeno Admin"
  end

  test "the overview sets its own title" do
    get "/admin"
    assert_select "title", text: "Overview · Tamareeno Admin"
  end

  test "the narrow-screen top bar has a menu button" do
    get "/admin"
    assert_select ".topbar button.menu-btn[aria-label='Open menu'][aria-expanded=false][aria-controls=admin-sidebar]"
    assert_select "aside#admin-sidebar"
  end
end

class Admin::LayoutTitleTest < ActionView::TestCase
  include AdminHelper

  def controller_name = "support"

  test "the fallback is the nav section" do
    assert_equal "Support · Tamareeno Admin", admin_page_title
  end

  test "a content_for title wins over the fallback" do
    content_for :title, "Ticket #42"
    assert_equal "Ticket #42 · Tamareeno Admin", admin_page_title
  end
end

class Admin::LayoutLookTest < ActionDispatch::IntegrationTest
  setup do
    AdminUser.create!(email: "look@coachna.app", name: "Look", password: "Secret123")
    post "/admin/login", params: { email: "look@coachna.app", password: "Secret123" }
  end

  test "the layout loads Readex Pro from /fonts and sets the Tamareeno tokens" do
    get "/admin"
    assert_includes response.body, "@font-face"
    assert_includes response.body, "/fonts/readex-pro/ReadexPro-400.ttf"
    assert_includes response.body, "--brand:#187A61"
    assert_includes response.body, "--bg:#F7FAF8"
    assert_includes response.body, 'font-family:"Readex Pro"'
    assert_not_includes response.body, "fonts.googleapis.com"
  end

  test "the side menu is light and uses the new labels" do
    get "/admin/clients"
    assert_select "nav.side a[href='/admin/coach-approvals']", text: /Coach approvals/
    assert_select "nav.side a[href='/admin/bookings']", text: /Bookings/
    assert_includes response.body, "aside{background:#fff"
    assert_match(/\.nav-count\{[^}]*background:var\(--urgent\)/, response.body)
    assert_select "aside .userbox button[aria-label='Log out']"
  end
end
