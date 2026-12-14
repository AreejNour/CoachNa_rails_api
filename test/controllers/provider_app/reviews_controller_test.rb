require "test_helper"

class ProviderApp::ReviewsControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @seq = 0
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "approved")
    @owner = owner_for(@provider)
    @token = ProviderApp::AccessToken.sign(@owner.id)
  end

  def auth_headers = { "Authorization" => "Bearer #{@token}" }
  def data = response.parsed_body["data"]

  def owner_for(provider)
    @seq += 1
    GymUser.create!(provider: provider, name: "Owner", phone: "+20109988#{@seq.to_s.rjust(4, '0')}",
                    password_hash: HASH, is_owner: true, status: "active")
  end

  def client(name = "Nour Ali")
    @seq += 1
    Client.create!(full_name: name, phone: "+20101234#{@seq.to_s.rjust(4, '0')}", password_hash: "h")
  end

  def training_review(rating:, provider: @provider, status: "visible", at: Time.current, name: "Nour Ali")
    TrainingReview.create!(provider: provider, client: client(name), rating: rating, body: "Good",
                           status: status, created_at: at)
  end

  test "index returns visible reviews newest first with summary" do
    older = training_review(rating: 5, at: 2.days.ago)
    newer = training_review(rating: 4, at: 1.day.ago)

    get "/provider/reviews", headers: auth_headers, as: :json

    assert_response :ok
    assert_equal({ "averageRating" => 4.5, "reviewCount" => 2 }, data["summary"])
    assert_equal [ newer.id, older.id ], data["reviews"].map { _1["id"] }
    assert_equal %w[id rating body tags coachName reviewerFirstName createdAt].sort, data["reviews"].first.keys.sort
    assert_equal "Nour", data["reviews"].first["reviewerFirstName"]
  end

  test "an academy review says which coach it is about and what the client ticked; one client may rate two coaches" do
    academy = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved")
    sara = GymUser.create!(provider: academy, name: "Sara Coach", phone: "+201099770001", password_hash: HASH, status: "active")
    nour = client
    TrainingReview.create!(provider: academy, client: nour, coach: sara, rating: 5, tags: %w[on_time kind], created_at: 1.hour.ago)
    TrainingReview.create!(provider: academy, client: nour, coach: owner_for(academy), rating: 4)
    assert_raises(ActiveRecord::RecordNotUnique) do
      TrainingReview.transaction(requires_new: true) { TrainingReview.create!(provider: academy, client: nour, coach: sara, rating: 1) }
    end

    reviews = ProviderApp::ReviewList.call(academy)[:reviews]
    assert_equal [ [ "Owner", [] ], [ "Sara Coach", %w[on_time kind] ] ], reviews.map { _1.values_at(:coachName, :tags) }
  end

  test "average rounds to one decimal" do
    [ 5, 4, 4 ].each { |r| training_review(rating: r) }

    get "/provider/reviews", headers: auth_headers, as: :json

    assert_in_delta 4.3, data["summary"]["averageRating"], 0.0001
  end

  test "zero reviews" do
    get "/provider/reviews", headers: auth_headers, as: :json

    assert_response :ok
    assert_equal({ "averageRating" => nil, "reviewCount" => 0 }, data["summary"])
    assert_equal [], data["reviews"]
  end

  test "hidden excluded" do
    training_review(rating: 5)
    hidden = training_review(rating: 1, status: "hidden")

    get "/provider/reviews", headers: auth_headers, as: :json

    assert_equal({ "averageRating" => 5.0, "reviewCount" => 1 }, data["summary"])
    assert_not_includes data["reviews"].map { _1["id"] }, hidden.id
  end

  test "scoped to provider" do
    other = Provider.create!(name: "Other", kind: "trainer", status: "approved")
    theirs = training_review(rating: 2, provider: other)

    get "/provider/reviews", headers: auth_headers, as: :json

    assert_not_includes data["reviews"].map { _1["id"] }, theirs.id
    assert_equal 0, data["summary"]["reviewCount"]
  end

  test "blank name" do
    training_review(rating: 4, name: "")

    get "/provider/reviews", headers: auth_headers, as: :json

    assert_equal "", data["reviews"].first["reviewerFirstName"]
  end

  test "gym reads gym_reviews" do
    gym = Provider.create!(name: "Gym", kind: "gym", status: "approved")
    @token = ProviderApp::AccessToken.sign(owner_for(gym).id)
    gym_review = GymReview.create!(provider: gym, client: client, rating: 3, status: "visible")
    training_review(rating: 5, provider: gym)

    get "/provider/reviews", headers: auth_headers, as: :json

    assert_equal [ gym_review.id ], data["reviews"].map { _1["id"] }
  end

  test "without token returns 401" do
    get "/provider/reviews", as: :json

    assert_response :unauthorized
    assert_equal({ "success" => false, "error" => "unauthorized" }, response.parsed_body)
  end
end
