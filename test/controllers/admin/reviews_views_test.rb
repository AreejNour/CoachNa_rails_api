require "test_helper"

class Admin::ReviewsViewsTest < ActionDispatch::IntegrationTest
  setup do
    AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
    @coach  = Coach.create!(full_name: "Coach One", phone: "+201000000301", password_hash: "h", status: "approved")
    @other  = Coach.create!(full_name: "Coach Two", phone: "+201000000302", password_hash: "h", status: "approved")
    @client = Client.create!(phone: "+201000000303", password_hash: "h", full_name: "Client One")
  end

  def review(coach, rating, status, body)
    CoachReview.create!(coach: coach, client: @client, rating: rating, status: status, body: body)
  end

  test "coach reviews tab lists all statuses with average and count of visible" do
    r1 = review(@coach, 5, "visible", "Body five")
    review(@coach, 2, "visible", "Body two")
    review(@coach, 1, "pending", "Body pending")
    review(@coach, 3, "rejected", "Body rejected")
    review(@other, 4, "visible", "Other coach body")

    get admin_coach_path(@coach, tab: "reviews")
    assert_response :ok
    %w[Body\ five Body\ two Body\ pending Body\ rejected].each { |b| assert_includes @response.body, b }
    assert_not_includes @response.body, "Other coach body"
    assert_includes @response.body, "3.5"
    assert_includes @response.body, "2 visible"
    assert_includes @response.body, admin_review_path(r1)
  end

  test "coach reviews tab with no reviews renders" do
    get admin_coach_path(@coach, tab: "reviews")
    assert_response :ok
    assert_includes @response.body, "No reviews yet"
  end

  test "client page lists reviews written, and renders with none" do
    get admin_client_path(@client)
    assert_response :ok
    assert_includes @response.body, "Reviews written"

    r = review(@coach, 4, "hidden", "Client wrote this")
    get admin_client_path(@client)
    assert_includes @response.body, "Client wrote this"
    assert_includes @response.body, "Coach One"
    assert_includes @response.body, admin_review_path(r)
  end

  test "reviews index filters by status, defaults to pending, unknown falls back" do
    review(@coach, 4, "pending", "P body")
    review(@coach, 4, "visible", "V body")
    review(@coach, 4, "rejected", "R body")
    review(@coach, 4, "hidden", "H body")

    { nil => "P body", "visible" => "V body", "rejected" => "R body", "hidden" => "H body", "bogus" => "P body" }.each do |s, shown|
      get admin_reviews_path(status: s)
      assert_response :ok
      %w[P\ body V\ body R\ body H\ body].each do |b|
        assert_equal(b == shown, @response.body.include?(b), "status=#{s.inspect} #{b}")
      end
    end

    get admin_reviews_path(status: "all")
    %w[P\ body V\ body R\ body H\ body].each { |b| assert_includes @response.body, b }
  end
end
