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
    assert_equal [], data["branchScores"]
    assert_equal [ newer.id, older.id ], data["reviews"].map { _1["id"] }
    assert_equal %w[id rating body tags coachId coachName branchId branchName branchRating reviewerFirstName createdAt].sort, data["reviews"].first.keys.sort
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

  test "what the filters need: whose review it is, where, and the ratings of a branch alone" do
    academy = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved")
    owner = owner_for(academy)
    main = Branch.create!(provider: academy, name: "Main", status: "active")
    nour = client
    mona = client("Mona Ali")
    both = SecureRandom.uuid
    TrainingReview.create!(provider: academy, client: nour, coach: owner, rating: 5, booking_id: both)
    BranchReview.create!(provider: academy, client: nour, branch: main, booking_id: both, rating: 4)
    alone = BranchReview.create!(provider: academy, client: mona, branch: main, booking_id: SecureRandom.uuid, rating: 2, created_at: 1.hour.ago)
    BranchReview.create!(provider: academy, client: client("Omar"), branch: main, booking_id: SecureRandom.uuid, rating: 1, status: "hidden")

    get "/provider/reviews", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(owner.id)}" }, as: :json

    assert_equal [ [ owner.id, main.id, 4 ] ], data["reviews"].map { _1.values_at("coachId", "branchId", "branchRating") }
    assert_equal [ { "id" => alone.id, "branchId" => main.id, "branchName" => "Main", "branchRating" => 2, "reviewerFirstName" => "Mona", "createdAt" => alone.created_at.iso8601 } ],
                 data["branchOnly"]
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

  # An academy with a branch, signed in as its owner.
  def sign_in_academy
    @academy = Provider.create!(name: "Blue Wave", kind: "academy", status: "approved")
    @token = ProviderApp::AccessToken.sign(owner_for(@academy).id)
    @maadi = Branch.create!(provider: @academy, name: "Maadi", gender_policy: "mixed", working_hours: {}, status: "active")
  end

  def branch_review(rating:, branch: @maadi, status: "visible", by: client, booking_id: nil)
    BranchReview.create!(provider: @academy, branch: branch, client: by, rating: rating, status: status, booking_id: booking_id)
  end

  # The same numbers as coaches_api src/training/academy-score.test.ts: both apps must show one score.
  test "an academy's score is the average of its coaches and its branches" do
    sign_in_academy
    training_review(rating: 5, provider: @academy)
    training_review(rating: 4, provider: @academy)
    get "/provider/reviews", headers: auth_headers, as: :json
    assert_equal 4.5, data["summary"]["averageRating"]
    assert_equal({ "averageRating" => nil, "reviewCount" => 0 }, data["summary"]["branches"])

    branch_review(rating: 5)
    branch_review(rating: 1, status: "hidden")
    get "/provider/reviews", headers: auth_headers, as: :json
    assert_equal 4.8, data["summary"]["averageRating"]
    assert_equal 2, data["summary"]["reviewCount"]
    assert_equal({ "averageRating" => 4.5, "reviewCount" => 2 }, data["summary"]["coaches"])
    assert_equal({ "averageRating" => 5.0, "reviewCount" => 1 }, data["summary"]["branches"])
  end

  test "each open branch has its own score, rated or not" do
    sign_in_academy
    zamalek = Branch.create!(provider: @academy, name: "Zamalek", gender_policy: "mixed", working_hours: {}, status: "active")
    Branch.create!(provider: @academy, name: "Closed", gender_policy: "mixed", working_hours: {}, status: "hidden")
    branch_review(rating: 4)
    branch_review(rating: 5)
    get "/provider/reviews", headers: auth_headers, as: :json

    assert_equal [
      { "id" => @maadi.id, "name" => "Maadi", "averageRating" => 4.5, "reviewCount" => 2 },
      { "id" => zamalek.id, "name" => "Zamalek", "averageRating" => nil, "reviewCount" => 0 }
    ], data["branchScores"]
    assert_nil data["summary"]["averageRating"], "no coach review yet"
  end

  test "a review shows the branch stars given after the same session" do
    sign_in_academy
    nour = client
    booking = SecureRandom.uuid
    TrainingReview.create!(provider: @academy, client: nour, rating: 5, booking_id: booking, created_at: 1.hour.ago)
    branch_review(rating: 3, by: nour, booking_id: booking)
    training_review(rating: 4, provider: @academy)
    get "/provider/reviews", headers: auth_headers, as: :json

    assert_equal [ [ 4, nil, nil ], [ 5, "Maadi", 3 ] ], data["reviews"].map { _1.values_at("rating", "branchName", "branchRating") }
  end
end
