require "test_helper"

# Proves the shared list-page vocabulary: clickable rows, scroll wrapper, empty line, filters, UI partial.
class Admin::ListStructureTest < ActionDispatch::IntegrationTest
  setup do
    AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  test "providers list wraps the table in scroll-x and rows link to the show page" do
    provider = Provider.create!(name: "Champions Academy", status: "approved", profile_submitted_at: Time.current)
    GymUser.create!(provider: provider, name: "Owner", phone: "+201550000001", password_hash: "h", is_owner: true)

    get admin_providers_path
    assert_response :ok
    assert_select ".scroll-x table"
    assert_select "tr.clickable[data-href=?]", admin_provider_path(provider)
    assert_select ".lf a.lf-chip"
  end

  test "an empty list renders a single .empty line and no table" do
    get admin_providers_path(status: "rejected")
    assert_response :ok
    assert_select "p.empty", text: "No providers match this view."
    assert_select "table", count: 0
  end

  test "the layout carries the shared ui styles and the row-click script" do
    get admin_providers_path
    assert_includes response.body, "tr.clickable"
    assert_includes response.body, ".lf-chip"
  end
  test "flash messages carry an icon and a close button" do
    patch "/admin/features/sports/padel", params: { enabled: "0" }
    follow_redirect!
    assert_select ".flash.notice svg.i"
    assert_select ".flash.notice button.flash-x[aria-label='Close message']"
  end
end
