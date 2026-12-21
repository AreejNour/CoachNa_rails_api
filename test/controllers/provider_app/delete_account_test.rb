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

  KEY = "k" * 40
  def finish
    ENV["INTERNAL_JOBS_KEY"] = KEY
    post "/internal/deletions/finish", headers: { "X-Internal-Key" => KEY }
    ENV.delete("INTERNAL_JOBS_KEY")
    assert_response :ok
    body["data"]
  end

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

  test "a private coach with a booked client waits: still signed in, the session kept, deleted once it is over" do
    travel_to Time.zone.parse("2027-01-10 12:00")
    make_place(kind: "trainer")
    with_password(@owner)
    slot = session(coach: @owner, at: Time.zone.parse("2027-01-20 17:00")).tap { book(_1) }
    delete_account(@owner)
    assert_response :ok
    assert_equal({ "deleted" => false, "scheduled" => true, "deleteOn" => "2027-01-20" }, body["data"])
    assert_equal [ "open", "approved" ], [ slot.reload.status, @provider.reload.status ]
    assert_not_nil @provider.deletion_requested_at
    get "/provider/me", headers: bearer(@owner)
    assert_response :ok
    assert_not_nil body["data"]["provider"]["deletionRequestedAt"]

    delete_account(@owner)
    assert_equal "2027-01-20", body["data"]["deleteOn"]

    assert_equal [ 0, 1 ], finish.values_at("deleted", "waiting")
    travel_to Time.zone.parse("2027-01-20 19:00")
    assert_equal [ 1, 0 ], finish.values_at("deleted", "waiting")
    assert_equal "deleted", @provider.reload.status
  end

  test "keep my account takes the deletion back, and the hourly finish leaves it alone" do
    make_place(kind: "trainer")
    with_password(@owner)
    package(used: 2)
    delete_account(@owner)
    post "/provider/me/deletion/keep", headers: bearer(@owner)
    assert_response :ok
    assert_nil @provider.reload.deletion_requested_at
    post "/provider/me/deletion/keep", headers: bearer(@owner)
    assert_response :not_found
    Subscription.update_all(sessions_used: 8)
    assert_equal 0, finish["deleted"]
    assert_equal "approved", @provider.reload.status
  end

  test "an academy coach can't take back the academy's deletion" do
    post "/provider/me/deletion/keep", headers: bearer(@sara)
    assert_response :forbidden
  end

  test "the hourly finish is there only with the right key" do
    post "/internal/deletions/finish"
    assert_response :not_found
    post "/internal/deletions/finish", headers: { "X-Internal-Key" => "wrong" }
    assert_response :not_found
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

  test "the preview says when the account goes while a client still has sessions to book" do
    travel_to Time.zone.parse("2027-01-10 12:00")
    make_place(kind: "trainer")
    sub = package(used: 2, ends_at: Time.zone.parse("2027-02-14 20:00"))
    get "/provider/me/deletion", headers: bearer(@owner)
    assert_response :ok
    assert_equal({ "deleteOn" => "2027-02-14", "requested" => false, "clients" => 1, "sessions" => 0 }, body["data"])
    sub.update_columns(sessions_used: 8)
    get "/provider/me/deletion", headers: bearer(@owner)
    assert_equal [ nil, 0 ], body["data"].values_at("deleteOn", "clients")
  end

  test "the preview reads the same number of times for 1 package as for 20" do
    make_place(kind: "trainer")
    package(used: 1)
    one = trips { get "/provider/me/deletion", headers: bearer(@owner) }.size
    19.times { package(used: 1) }
    assert_equal one, trips { get "/provider/me/deletion", headers: bearer(@owner) }.size
    assert_equal 1, body["data"]["clients"]
  end

  test "an academy coach's deletion never waits; a gym gets no preview" do
    package(used: 2)
    get "/provider/me/deletion", headers: bearer(@sara)
    assert_nil body["data"]["deleteOn"]
    make_place(kind: "gym")
    get "/provider/me/deletion", headers: bearer(@owner)
    assert_response :forbidden
  end

  test "a gym is refused" do
    make_place(kind: "gym")
    with_password(@owner)
    delete_account(@owner)
    assert_response :forbidden
  end
end
