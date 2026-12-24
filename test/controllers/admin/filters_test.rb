require "test_helper"

# Every admin list uses admin/shared/_filters, and it behaves the same on all of them.
class Admin::FiltersTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  def academy(name, status: "approved")
    give_sports(Provider.create!(name: name, kind: "academy", status: status), "swimming").tap do |provider|
      @phones = (@phones || 0) + 1
      GymUser.create!(provider: provider, name: "Owner #{name}", phone: format("+20155%07d", @phones), password_hash: HASH, is_owner: true)
    end
  end

  def hrefs(selector) = css_select(selector).map { _1["href"] }

  SEARCH_LISTS = %w[chats clients coaches providers subscriptions support].freeze

  SEARCH_LISTS.each do |list|
    test "#{list}: a search box, the Filters button and its panel" do
      get "/admin/#{list}"
      assert_response :ok
      assert_select ".lf form.lf-search input[type=search][name=q]"
      assert_select ".lf details.lf-menu summary", text: /Filters/
      assert_select ".lf-panel a.lf-chip", text: "All"
      assert_select ".lf-panel a.lf-show", text: /\AShow \d+ /
      assert_select ".lf select", count: 0
    end
  end

  %w[reviews promo-codes].each do |list|
    test "#{list}: one short choice is a row, with no panel" do
      get "/admin/#{list}"
      assert_response :ok
      assert_select ".lf a.lf-chip", text: "All"
      assert_select ".lf-menu, .lf-search", count: 0
    end
  end

  test "what is on is counted, shown, removable, and narrows the list" do
    academy("Nile Swim")
    academy("Waiting Club", status: "pending_review")
    get admin_providers_path(status: "approved", kind: "academy", q: "i")
    assert_select ".lf-badge", text: "2"
    assert_equal [ "Remove the Approved filter", "Remove the Academy filter" ], css_select("a.lf-tag").map { _1["aria-label"] }
    assert_equal [ admin_providers_path(kind: "academy", q: "i"), admin_providers_path(q: "i", status: "approved") ], hrefs("a.lf-tag")
    assert_equal [ admin_providers_path(q: "i") ], hrefs("a.lf-clear").uniq
    assert_select ".lf-results", text: "1 provider"
    assert_select "td .name", text: "Nile Swim"
    assert_select "td .name", text: "Waiting Club", count: 0
  end

  test "searching keeps the filters, and clearing the search keeps them too" do
    get admin_providers_path(status: "approved", q: "nile")
    assert_select "form.lf-search[action=?]", admin_providers_path
    assert_select "form.lf-search input[type=hidden][name=status][value=approved]"
    assert_select "form.lf-search input[type=hidden][name=q]", count: 0
    assert_equal [ admin_providers_path(status: "approved") ], hrefs("a.lf-x")
  end

  test "a choice in the panel keeps it open; a fresh page has it closed" do
    get admin_providers_path
    assert_select "details.lf-menu[open]", count: 0
    get hrefs(".lf-panel a.lf-chip").last
    assert_select "details.lf-menu[open]"
    assert_empty hrefs("a.lf-show").grep(/filters=/)
  end

  test "an action from a list that had the panel open goes back to it closed" do
    client = Client.create!(phone: "+201550009999", password_hash: HASH, full_name: "Ann", status: "active")
    { "/admin/clients?filters=open&status=active" => "/admin/clients?status=active", "/admin/clients?filters=open" => "/admin/clients",
      "/admin/clients?q=a&filters=open" => "/admin/clients?q=a" }.each do |from, to|
      client.update!(status: "active")
      post admin_suspend_client_path(client), params: { return_to: from }
      assert_redirected_to to
    end
  end

  test "support opens on Needs attention and says so; Clear all shows every ticket" do
    get admin_support_tickets_path
    assert_equal [ "Remove the Needs attention filter" ], css_select("a.lf-tag").map { _1["aria-label"] }
    assert_equal [ admin_support_tickets_path(status: "all") ], hrefs("a.lf-clear").uniq
    get admin_support_tickets_path(status: "all")
    assert_select "a.lf-tag", count: 0
  end

  test "a made-up value is ignored" do
    academy("Nile Swim")
    get admin_providers_path(status: "nonsense", kind: "nonsense")
    assert_select ".lf-badge, a.lf-tag", count: 0
    assert_select "td .name", text: "Nile Swim"
    get admin_subscriptions_path(status: "nonsense")
    assert_select ".lf-badge, a.lf-tag", count: 0
  end

  test "names and searches are escaped" do
    provider = academy("Nile Swim")
    GymUser.create!(provider: provider, name: "<b>Sara</b>", phone: "+201550008888", password_hash: HASH, status: "active", coaches: true)
    provider.gym_users.find_by(is_owner: true).update!(coaches: true)
    get admin_provider_sessions_path(provider)
    assert_includes response.body, "&lt;b&gt;Sara&lt;/b&gt;"
    assert_not_includes response.body, "<b>Sara</b>"
    get admin_providers_path(q: %("><script>alert(1)</script>))
    assert_not_includes response.body, "<script>alert(1)"
  end

  test "a provider's sessions: when, and coach, as rows" do
    provider = academy("Nile Swim")
    provider.gym_users.first.update!(coaches: true)
    sara = GymUser.create!(provider: provider, name: "Sara", phone: "+201550007777", password_hash: HASH, status: "active", coaches: true)
    get admin_provider_sessions_path(provider, range: "recent", coach: sara.id)
    assert_equal [ "Last 7 days", "Sara" ], css_select("a.lf-chip.on").map { _1.text.strip }
    assert_includes hrefs("a.lf-chip"), admin_provider_sessions_path(provider, coach: sara.id)
    assert_includes hrefs("a.lf-chip"), admin_provider_sessions_path(provider, range: "recent")
  end

  test "no admin page draws a filter of its own" do
    views = Dir[Rails.root.join("app/views/admin/**/*.erb")].reject { _1.end_with?("shared/_filters.html.erb") }
    assert_operator views.size, :>, 40
    own = views.select { File.read(_1).match?(/class="[^"]*\b(lf-|filter-tabs|filter-bar|filters\b|search-form)|this\.form\.submit\(\)/) }
    assert_empty own
  end
end
