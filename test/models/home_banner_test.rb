require "test_helper"

class HomeBannerTest < ActiveSupport::TestCase
  @@seq = 0

  def uniq_phone
    @@seq += 1
    format("+20125%07d", @@seq)
  end

  def build(attrs = {})
    HomeBanner.new({ image_key: "home-banners/x.jpg", image_mime: "image/jpeg",
                     title_en: "Train with a coach", title_ar: "تمرّن مع مدرب",
                     cta_en: "Find a coach", cta_ar: "اختار مدربك", target: "private_coaches" }.merge(attrs))
  end

  def coach(status)
    Coach.create!(full_name: "Banner Coach", phone: uniq_phone, password_hash: "h", status: status)
  end

  def provider(status)
    Provider.create!(kind: "academy", name: "Sharks", status: status)
  end

  def errors_on(banner)
    banner.valid?
    banner.errors.full_messages.join(" | ")
  end

  test "a complete banner is valid" do
    assert build.valid?
  end

  test "texts are required and kept short" do
    assert_match "Title en can't be blank", errors_on(build(title_en: ""))
    assert_match "Cta ar can't be blank", errors_on(build(cta_ar: " "))
    assert_match "Title en is too long (maximum is 60 characters)", errors_on(build(title_en: "a" * 61))
    assert_match "Cta en is too long (maximum is 20 characters)", errors_on(build(cta_en: "a" * 21))
    assert_match "Tag en is too long (maximum is 24 characters)", errors_on(build(tag_en: "a" * 25, tag_ar: "ب"))
  end

  test "the tag needs both languages or neither" do
    assert_match "Tag needs both English and Arabic, or neither", errors_on(build(tag_en: "Padel"))
    assert build(tag_en: "Padel", tag_ar: "بادل").valid?
    blank = build(tag_en: " ", tag_ar: "")
    assert blank.valid?
    assert_nil blank.tag_en
  end

  test "a list target takes no id, a coach or provider target needs an approved one" do
    assert_match "Target is not included in the list", errors_on(build(target: "food"))
    assert_match "Choose which coach", errors_on(build(target: "coach"))
    assert_match "Choose which coach", errors_on(build(target: "coach", target_id: coach("suspended").id))
    assert build(target: "coach", target_id: coach("approved").id).valid?
    assert_match "Choose which provider", errors_on(build(target: "provider", target_id: provider("pending_review").id))
    assert build(target: "provider", target_id: provider("approved").id).valid?
    list = build(target: "gyms", target_id: coach("approved").id)
    assert list.valid?
    assert_nil list.target_id
  end

  test "the end must come after the start" do
    now = Time.current
    assert_match "Ends at must be after the start", errors_on(build(starts_at: now, ends_at: now - 1.hour))
    assert build(starts_at: now, ends_at: now + 1.hour).valid?
  end

  test "a new banner goes last" do
    first = build.tap(&:save!)
    second = build.tap(&:save!)
    assert_equal first.position + 1, second.position
  end

  test "status follows the switch and the dates" do
    now = Time.current
    assert_equal "live", build.status(now)
    assert_equal "off", build(active: false).status(now)
    assert_equal "scheduled", build(starts_at: now + 1.day).status(now)
    assert_equal "ended", build(ends_at: now - 1.minute).status(now)
  end

  test "a banner whose coach stopped being approved shows as hidden, not live" do
    banner = build(target: "coach", target_id: coach("approved").id).tap(&:save!)
    Coach.find(banner.target_id).update_columns(status: "suspended")
    assert_equal "hidden", banner.reload.status
    assert_not_includes HomeBanner.live.to_a, banner
  end

  test "live lists switched-on banners inside their dates, in order" do
    now = Time.current
    b = build(position: 2).tap(&:save!)
    a = build(position: 1).tap(&:save!)
    build(active: false).save!
    build(starts_at: now + 1.day).save!
    build(ends_at: now - 1.day, starts_at: now - 2.days).save!
    assert_equal [ a, b ], HomeBanner.live(now).ordered.to_a
  end

  test "move! swaps places with the neighbour, and does nothing at the ends" do
    a = build.tap(&:save!)
    b = build.tap(&:save!)
    c = build.tap(&:save!)
    c.move!(:up)
    assert_equal [ a, c, b ], HomeBanner.ordered.to_a
    a.move!(:up)
    b.move!(:down)
    assert_equal [ a, c, b ], HomeBanner.ordered.to_a
  end
end
