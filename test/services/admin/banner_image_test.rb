require "test_helper"
require_relative "../../support/banner_images"

class Admin::BannerImageTest < ActiveSupport::TestCase
  include BannerImages

  def check(bytes, **opts)
    Admin::BannerImage.check!(upload(bytes, **opts))
  end

  def refusal(bytes, **opts)
    assert_raises(Admin::BannerImage::Invalid) { check(bytes, **opts) }.message
  end

  test "accepts a wide JPEG, PNG and WebP and returns the type the bytes show" do
    assert_equal "image/jpeg", check(jpeg(1600, 900))
    assert_equal "image/png", check(png(1200, 675), type: "image/png", name: "a.png")
    assert_equal "image/webp", check(webp(2400, 1350), type: "image/webp", name: "a.webp")
  end

  test "trusts the bytes, not the name or declared type" do
    assert_equal "image/png", check(png(1600, 900), type: "image/jpeg", name: "looks.jpg")
  end

  test "reads each format's width and height" do
    assert_equal [ 1600, 900 ], Admin::BannerImage.dimensions(jpeg(1600, 900), "image/jpeg")
    assert_equal [ 1200, 675 ], Admin::BannerImage.dimensions(png(1200, 675), "image/png")
    assert_equal [ 2400, 1350 ], Admin::BannerImage.dimensions(webp(2400, 1350), "image/webp")
  end

  test "refuses a photo narrower than 1200 px" do
    assert_match "at least 1200 px wide", refusal(jpeg(800, 450))
  end

  test "refuses a portrait or square photo" do
    assert_match "must be landscape", refusal(jpeg(1600, 1600))
    assert_match "must be landscape", refusal(png(1200, 2000), type: "image/png")
  end

  test "refuses a file over 5 MB" do
    assert_match "5 MB", refusal(jpeg(1600, 900) + ("\x00" * 5_000_000).b)
  end

  test "refuses other files named as photos" do
    assert_match "JPG, PNG or WebP", refusal("GIF89a....".b, name: "x.jpg")
    assert_match "JPG, PNG or WebP", refusal("%PDF-1.7 ...".b, name: "x.jpg")
  end

  test "refuses an empty or unreadable photo" do
    assert_match "JPG, PNG or WebP", refusal("".b)
    assert_match "couldn't read", refusal("\xFF\xD8\xFF\xE0\x00".b)
  end

  test "a phone photo stored landscape but shown portrait (EXIF orientation 6) is refused" do
    assert_match "must be landscape", refusal(jpeg(4000, 3000, orientation: 6))
    assert_equal "image/jpeg", check(jpeg(4000, 3000, orientation: 1))
  end

  test "something that isn't a file is refused, not a crash" do
    assert_raises(Admin::BannerImage::Invalid) { Admin::BannerImage.check!("not a file") }
  end

  test "stores the photo under home-banners/ and deletes it" do
    stored = Admin::BannerImage.store!(upload(png(1600, 900), type: "image/png"), "image/png")
    assert_match %r{\Ahome-banners/\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\.png\z}, stored[:key]
    assert_equal "image/png", stored[:mime]
    assert_equal png(1600, 900), Storage.current.read(stored[:key])
    Admin::BannerImage.delete(stored[:key])
    assert_raises(Storage::NotFound) { Storage.current.read(stored[:key]) }
  end
end
