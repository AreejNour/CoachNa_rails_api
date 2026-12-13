require "test_helper"
require_relative "../../support/banner_images"

class ProviderApp::PhotosControllerTest < ActionDispatch::IntegrationTest
  include BannerImages

  setup do
    @provider = make_provider
    @headers = headers_for(@provider.gym_users.first)
  end

  def make_provider(kind: "academy", status: "approved")
    @seq = (@seq || 0) + 1
    provider = Provider.create!(name: "P#{@seq}", kind: kind, status: status, sports: [])
    Branch.create!(provider: provider, name: "Main", status: "active")
    GymUser.create!(provider: provider, name: "Owner", phone: "+20108866#{@seq.to_s.rjust(4, "0")}", password_hash: "x",
                    is_owner: true, status: "active")
    provider
  end

  def headers_for(user) = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(user.id)}" }
  def add(bytes = jpeg(800, 600), headers: @headers) = post("/provider/photos", params: { file: upload(bytes) }, headers: headers)
  def ids = response.parsed_body["data"]["photos"].map { _1["id"] }

  test "adds photos, changes the cover and removes one with its file" do
    add
    assert_response :created
    add
    first, second = ids
    post "/provider/photos/#{second}/cover", headers: @headers
    assert_equal [ second, first ], ids

    get "/provider/photos/#{first}/file", headers: @headers
    assert_equal "image/jpeg", response.media_type

    key = ProviderPhoto.find(first).image_key
    delete "/provider/photos/#{first}", headers: @headers
    assert_equal [ second ], ids
    assert_raises(Storage::NotFound) { Storage.current.read(key) }
  end

  test "refuses a small photo, a missing file and one past the limit" do
    add(jpeg(300, 300))
    assert_response :bad_request
    post "/provider/photos", headers: @headers
    assert_response :bad_request
    ProviderApp::ProviderPhotos::MAX.times { |i| @provider.photos.create!(image_key: "k#{i}", image_mime: "image/jpeg") }
    add
    assert_response :conflict
    assert_equal "too many photos", response.parsed_body["error"]
  end

  test "only the owner of a private coach or academy page, and only while it can be edited" do
    coach = GymUser.create!(provider: @provider, name: "Coach", phone: "+201088660999", password_hash: "x", status: "active")
    add(headers: headers_for(coach))
    assert_response :forbidden
    add(headers: headers_for(make_provider(kind: "gym").gym_users.first))
    assert_response :forbidden
    add(headers: headers_for(make_provider(status: "pending_review").gym_users.first))
    assert_response :conflict

    theirs = make_provider.photos.create!(image_key: "x", image_mime: "image/jpeg")
    delete "/provider/photos/#{theirs.id}", headers: @headers
    assert_response :not_found
  end

  test "the admin adds, sees and removes photos" do
    AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    post admin_provider_photos_path(@provider), params: { photo: { image: upload(jpeg(800, 600)) } }
    assert_redirected_to "/admin/login"
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
    post admin_provider_photos_path(@provider), params: { photo: { image: upload(jpeg(800, 600)) } }
    photo = @provider.photos.sole
    get admin_provider_path(@provider)
    assert_select "img[src=?]", image_admin_provider_photo_path(@provider, photo)
    post admin_provider_photos_path(@provider), params: { photo: { image: upload(jpeg(200, 200)) } }
    assert_match(/at least 600 px/, flash[:alert])
    delete admin_provider_photo_path(@provider, photo)
    assert_equal 0, @provider.photos.count
  end
end
