require "test_helper"

class ProviderApp::HomeBannersControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "approved")
    owner = GymUser.create!(provider: @provider, name: "Owner", phone: "+201099880001",
                            password_hash: HASH, is_owner: true, status: "active")
    @token = ProviderApp::AccessToken.sign(owner.id)
  end

  def auth_headers = { "Authorization" => "Bearer #{@token}" }
  def banners = response.parsed_body.dig("data", "banners")

  def banner(attrs = {})
    HomeBanner.create!({ image_key: "home-banners/x.jpg", image_mime: "image/jpeg", title_en: "Set your hours",
                         title_ar: "حدد مواعيدك", cta_en: "Open", cta_ar: "افتح", audience: "coach",
                         target: "coach_schedule" }.merge(attrs))
  end

  test "requires a signed-in provider" do
    get "/provider/home-banners", as: :json
    assert_response :unauthorized
  end

  test "returns live coach banners in position order with their fields" do
    second = banner(title_en: "Second", tag_en: "Tip", tag_ar: "نصيحة")
    first = banner(title_en: "First", position: 0).tap { _1.update_columns(position: 0) }
    second.update_columns(position: 5)

    get "/provider/home-banners", headers: auth_headers, as: :json

    assert_response :ok
    assert_equal true, response.parsed_body["success"]
    assert_equal [ first.id, second.id ], banners.map { _1["id"] }
    assert_equal({ "id" => second.id, "titleEn" => "Second", "titleAr" => "حدد مواعيدك", "tagEn" => "Tip",
                   "tagAr" => "نصيحة", "ctaEn" => "Open", "ctaAr" => "افتح", "target" => "coach_schedule",
                   "imagePath" => "/home-banners/#{second.id}/image" }, banners.last)
  end

  test "leaves out client, switched-off and ended banners" do
    live = banner
    banner(active: false)
    banner(starts_at: 2.days.ago, ends_at: 1.day.ago)
    banner(starts_at: 1.day.from_now)
    banner(audience: "client", target: "gyms")

    get "/provider/home-banners", headers: auth_headers, as: :json

    assert_equal [ live.id ], banners.map { _1["id"] }
  end

  test "returns at most 10" do
    12.times { banner }
    get "/provider/home-banners", headers: auth_headers, as: :json
    assert_equal 10, banners.size
  end

  test "an academy coach who isn't the owner can read them too" do
    academy = Provider.create!(name: "Sharks", kind: "academy", status: "approved")
    member = GymUser.create!(provider: academy, name: "Coach", phone: "+201099880002",
                             password_hash: HASH, is_owner: false, status: "active")
    live = banner
    get "/provider/home-banners", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(member.id)}" }, as: :json
    assert_response :ok
    assert_equal [ live.id ], banners.map { _1["id"] }
  end
end
