require "test_helper"
require "support/delete_account"

# DELETE /provider/me: a coach deletes their own account from the coach app.
class ProviderApp::DeleteAccountTest < ActionDispatch::IntegrationTest
  include DeleteAccount

  setup do
    make_place
    with_password(@owner, @sara, @omar)
  end

  def bearer(user) = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(user.id)}" }
  def delete_account(user, password = PASSWORD, **more) = delete("/provider/me", params: { password: password, **more }, headers: bearer(user), as: :json)
  def body = response.parsed_body

  test "an academy coach deletes their account, and every phone is signed out" do
    other_phone = ProviderApp::RefreshTokens.issue(@sara.id)
    delete_account(@sara)
    assert_response :ok
    assert_equal({ "deleted" => true, "people" => 1, "placeDeleted" => false }, body["data"])

    get "/provider/me", headers: bearer(@sara)
    assert_response :unauthorized
    post "/provider/auth/refresh", params: { refreshToken: other_phone }, as: :json
    assert_response :unauthorized
  end

  test "an owner deletes the academy, and its coaches are signed out too" do
    delete_account(@owner)
    assert_response :ok
    assert_equal [ 3, true ], body["data"].values_at("people", "placeDeleted")
    get "/provider/me", headers: bearer(@omar)
    assert_response :unauthorized
  end

  test "a private coach deletes their account" do
    make_place(kind: "trainer")
    with_password(@owner)
    delete_account(@owner)
    assert_response :ok
    assert_equal "deleted", @provider.reload.status
  end

  test "a wrong password keeps the app signed in" do
    delete_account(@sara, "nope")
    assert_response :unprocessable_content
    assert_equal "wrong_password", body["error"]
    assert_equal "active", @sara.reload.status
  end

  test "booked sessions ahead come back to the app" do
    slot = session.tap { book(_1) }
    delete_account(@sara)
    assert_response :conflict
    assert_equal [ "booked sessions ahead", 1, slot.id ], [ body["error"], body["count"], body["booked"].sole["id"] ]
  end

  test "a private coach sees their booked sessions, then goes on and cancels them" do
    make_place(kind: "trainer")
    with_password(@owner)
    slot = session(coach: nil).tap { book(_1) }
    delete_account(@owner)
    assert_response :conflict
    delete_account(@owner, cancelBooked: body["count"])
    assert_response :ok
    assert_equal "cancelled", slot.reload.status
  end

  test "no password is a 400" do
    delete("/provider/me", headers: bearer(@sara), as: :json)
    assert_response :bad_request
  end

  test "after 10 tries the account waits" do
    store = ActiveSupport::Cache::MemoryStore.new
    swap_method(Rails, :cache, -> { store }) do
      10.times { delete_account(@sara, "nope") }
      delete_account(@sara)
    end
    assert_response :too_many_requests
    assert_equal "active", @sara.reload.status
  end

  test "a gym is refused" do
    make_place(kind: "gym")
    with_password(@owner)
    delete_account(@owner)
    assert_response :forbidden
  end
end
