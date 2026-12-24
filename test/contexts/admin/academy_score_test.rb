require "test_helper"

# Owner decision A, 2026-12-24: the admin shows an academy's score the way clients see it (ProviderApp::ReviewList.summary,
# coaches_api academy-score.ts): (coach reviews average + branch ratings average) / 2, the coaches' average until a branch is
# rated, none without a coach review; the count is the coach reviews.
class Admin::AcademyScoreTest < ActiveSupport::TestCase
  @@seq = 0
  setup do
    @place = Provider.create!(name: "Score Academy", kind: "academy", status: "approved")
    @branch = Branch.create!(provider: @place, name: "Maadi", status: "active")
  end

  def client = Client.create!(full_name: "C #{@@seq += 1}", phone: format("+20158%07d", @@seq), password_hash: "h")
  def coach_review(rating, status: "visible") = TrainingReview.create!(client: client, provider: @place, rating: rating, status: status, body: "b")
  def branch_rating(rating, status: "visible") = BranchReview.create!(client: client, provider: @place, branch: @branch, rating: rating, status: status)
  def scores
    [ Admin::ProviderHeaderContext.load(provider_id: @place.id).then { [ _1.rating, _1.reviews ] },
      Admin::ProviderListContext.load(ids: [ @place.id ])[@place.id].then { [ _1.rating, _1.reviews ] },
      Admin::ProviderReviewsContext.for_place(provider_id: @place.id, page: 1).then { [ _1.score, _1.shown ] } ]
  end
  def clients_see = ProviderApp::ReviewList.summary(@place.reload).values_at(:averageRating, :reviewCount)

  test "coach reviews 4 and 5, branch ratings 2: 3.3 everywhere, as clients see it" do
    coach_review(4); coach_review(5); branch_rating(2); branch_rating(2, status: "hidden")
    assert_equal [ 3.3, 2 ], clients_see
    assert_equal [ [ 3.3, 2 ] ] * 3, scores
  end

  test "until a branch is rated it is the coaches' average" do
    coach_review(4); coach_review(5)
    assert_equal [ [ 4.5, 2 ] ] * 3, scores
  end

  test "branch ratings alone give no score" do
    branch_rating(5)
    assert_equal [ nil, 0 ], clients_see
    assert_equal [ [ nil, 0 ] ] * 3, scores
  end
end
