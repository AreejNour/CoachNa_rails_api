require "test_helper"

# Reviews of academies and private coaches (milestone 7b, owner decisions 2026-12-24): the list, the provider's Reviews tab,
# and Hide / Show on one review.
class Admin::ProviderReviewsTest < ActionDispatch::IntegrationTest
  setup do
    AdminUser.create!(email: "reviews@coachna.app", name: "Reviews", password: "Secret123")
    post "/admin/login", params: { email: "reviews@coachna.app", password: "Secret123" }
    @place = Provider.create!(name: "Nile Swim", kind: "academy", status: "approved")
  end

  @@seq = 0
  def review(rating: 5, status: "visible", body: "Great", at: Time.current)
    @@seq += 1
    client = Client.create!(full_name: "Client #{@@seq}", phone: format("+20161%07d", @@seq), password_hash: "h")
    TrainingReview.create!(client: client, provider: @place, rating: rating, status: status, body: body, created_at: at)
  end

  test "the menu's Reviews opens every review of academies and private coaches, 50 a page, with Shown and Hidden chips" do
    51.times { |i| review(at: Time.current - i.minutes) }
    hidden = review(status: "hidden", body: "Rude words")
    get "/admin"
    assert_select "nav.side a[href='/admin/provider-reviews']", /Reviews/
    get "/admin/provider-reviews"
    assert_select "tbody tr", 50
    assert_select ".pager a", text: /Next/
    get "/admin/provider-reviews", params: { status: "hidden" }
    assert_select "tbody tr", 1
    assert_select "td", text: /Rude words/
    assert_select "form[action=?][data-confirm]", "/admin/provider-reviews/#{hidden.id}/show"
  end

  test "Hide hides a shown review, Show shows it again, and a stale click changes nothing" do
    r = review
    post "/admin/provider-reviews/#{r.id}/hide"
    assert_redirected_to "/admin/provider-reviews"
    assert_equal "hidden", r.reload.status
    post "/admin/provider-reviews/#{r.id}/hide"
    assert_equal "This review was already hidden.", flash[:alert]
    post "/admin/provider-reviews/#{r.id}/show", params: { return_to: "/admin/providers/#{@place.id}/reviews" }
    assert_redirected_to "/admin/providers/#{@place.id}/reviews"
    assert_equal "visible", r.reload.status
  end

  test "an unknown review is not found" do
    post "/admin/provider-reviews/00000000-0000-0000-0000-000000000000/hide"
    assert_response :not_found
  end

  test "the provider's Reviews tab shows its score from shown reviews only, the stars, and its newest reviews" do
    review(rating: 5); review(rating: 4); review(rating: 1, status: "hidden")
    get "/admin/providers/#{@place.id}/reviews"
    assert_response :ok
    assert_select "nav.prov-tabs a.on", "Reviews"
    assert_select ".rv-score b", "4.5"
    assert_select ".rv-score", /2 shown reviews/
    assert_select ".rv-stars .rv-star", 5
    assert_select ".rv-list .rv-item", 3
  end
end
