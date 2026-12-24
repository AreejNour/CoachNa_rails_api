require "test_helper"

# A page number past the end of a list (an old link, a hand-typed address) still offers a way back to the first page.
class Admin::ListPastEndTest < ActionDispatch::IntegrationTest
  setup do
    AdminUser.create!(email: "pages@coachna.app", name: "Pages", password: "Secret123")
    post "/admin/login", params: { email: "pages@coachna.app", password: "Secret123" }
  end

  %w[/admin/providers /admin/bookings /admin/provider-reviews /admin/provider-chats].each do |path|
    test "#{path} past its last page links back to the first page" do
      get path, params: { page: 99 }
      assert_response :ok
      assert_select ".card a.first-page[href*='page=1']", /first page/
    end
  end
end
