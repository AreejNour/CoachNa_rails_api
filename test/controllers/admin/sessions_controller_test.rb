require "test_helper"

class Admin::SessionsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
  end

  test "GET /admin/login renders the form" do
    get "/admin/login"
    assert_response :ok
  end

  test "POST /admin/login with right creds signs in and redirects to /admin" do
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
    assert_redirected_to "/admin"
    assert_equal @admin.id, session[:admin_id]
  end

  test "POST /admin/login with wrong password re-renders and sets no session" do
    post "/admin/login", params: { email: "team@coachna.app", password: "wrong" }
    assert_response :ok
    assert_nil session[:admin_id]
  end

  test "DELETE /admin/logout clears the session and redirects to login" do
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
    delete "/admin/logout"
    assert_redirected_to "/admin/login"
    assert_nil session[:admin_id]
  end

  test "GET /admin without a session redirects to login" do
    get "/admin"
    assert_redirected_to "/admin/login"
  end

  test "the login page shows the Tamareeno panel and a Log in form" do
    get "/admin/login"
    assert_response :ok
    assert_select "h2", "Log in"
    assert_select "form[action='/admin/login'] input[type=email][name=email][autocomplete=username]"
    assert_select "form input[type=password][name=password][autocomplete=current-password]"
    assert_select "button.show-password[aria-label='Show password']"
    assert_select ".login-panel img[src='/logo-tile.svg']"
  end

  def with_cache(&block)
    store = ActiveSupport::Cache::MemoryStore.new
    swap_method(Rails, :cache, -> { store }, &block)
  end

  def sign_in(email, password, ip)
    post "/admin/login", params: { email: email, password: password }, headers: { "REMOTE_ADDR" => ip }
  end

  test "the 11th sign-in for one email is refused, whatever its case, the IP or the password" do
    with_cache do
      10.times { |i| sign_in("team@coachna.app", "wrong", "10.0.0.#{i + 1}") }
      sign_in(" TEAM@coachna.app", "Secret123", "10.0.1.1")
      assert_response :too_many_requests
      assert_select ".flash.alert", text: /Too many sign-in attempts. Try again in 15 minutes./
      assert_nil session[:admin_id]
    end
  end

  test "the 11th sign-in from one IP is refused" do
    with_cache do
      10.times { |i| sign_in("nobody#{i}@x.com", "wrong", "10.0.0.9") }
      sign_in("team@coachna.app", "Secret123", "10.0.0.9")
      assert_response :too_many_requests
    end
  end
end
