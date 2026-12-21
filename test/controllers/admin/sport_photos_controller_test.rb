require "test_helper"
require_relative "../../support/banner_images"

class Admin::SportPhotosControllerTest < ActionDispatch::IntegrationTest
  include BannerImages

  setup { AdminUser.create!(email: "team@coachna.app", name: "Team Lead", password: "Secret123") }

  def sign_in = post("/admin/login", params: { email: "team@coachna.app", password: "Secret123" })
  def send_photo(sport, bytes) = patch(admin_sport_photo_path(sport), params: { sport_photo: { image: upload(bytes) } })
  def tennis = Sport.find_by!(key: "tennis")
  def with_photo = Sport.where.not(photo_key: nil)

  test "needs sign-in" do
    get admin_sport_photos_path
    assert_redirected_to "/admin/login"
    send_photo("tennis", jpeg(800, 800))
    assert_redirected_to "/admin/login"
    assert_equal 0, with_photo.count
  end

  test "uploads, replaces and removes a sport's photo, in sports.photo_key" do
    sign_in
    send_photo("tennis", jpeg(800, 800))
    assert_redirected_to admin_sport_photos_path
    assert_equal "Tennis photo saved.", flash[:notice]
    first = tennis.photo_key

    send_photo("tennis", png(700, 900))
    assert_equal "image/png", tennis.photo_mime
    key = tennis.photo_key
    assert_raises(Storage::NotFound) { Storage.current.read(first) }

    get admin_sport_photos_path
    assert_select ".sub", text: /1 of 11 sports/
    assert_equal %w[Swimming Football Padel Tennis], css_select("tbody .name").first(4).map(&:text)
    get image_admin_sport_photo_path("tennis")
    assert_equal "image/png", response.media_type

    delete admin_sport_photo_path("tennis")
    assert_equal 0, with_photo.count
    assert_nil tennis.photo_mime
    assert_raises(Storage::NotFound) { Storage.current.read(key) }
    get image_admin_sport_photo_path("tennis")
    assert_response :not_found
  end

  test "refuses a small photo, no photo and an unknown sport" do
    sign_in
    send_photo("tennis", jpeg(400, 400))
    assert_match(/at least 600 px/, flash[:alert])
    patch admin_sport_photo_path("tennis")
    assert_match(/Choose a photo/, flash[:alert])
    send_photo("chess", jpeg(800, 800))
    assert_response :not_found
    assert_equal 0, with_photo.count
  end

  test "a home banner can open Find training for a child" do
    banner = HomeBanner.create!(image_key: "x", image_mime: "image/jpeg", title_en: "Kids", title_ar: "أطفال",
                                cta_en: "Find", cta_ar: "ابحث", target: "kids_training")
    assert_equal "Find training for a child", banner.target_label
  end
end
