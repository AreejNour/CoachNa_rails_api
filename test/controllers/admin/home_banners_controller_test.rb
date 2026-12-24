require "test_helper"
require_relative "../../support/banner_images"

class Admin::HomeBannersControllerTest < ActionDispatch::IntegrationTest
  include BannerImages
  @@seq = 0

  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team Lead", password: "Secret123")
  end

  def sign_in
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  def uniq_phone
    @@seq += 1
    format("+20126%07d", @@seq)
  end

  def stored_keys
    dir = File.join(Storage.local_dir, "home-banners")
    Dir.exist?(dir) ? Dir.children(dir).map { |f| "home-banners/#{f}" } : []
  end

  def make_banner(attrs = {})
    key = "home-banners/#{SecureRandom.uuid}.jpg"
    Storage.current.put(key, jpeg(1600, 900), mime_type: "image/jpeg")
    HomeBanner.create!({ image_key: key, image_mime: "image/jpeg", title_en: "Swim at an academy",
                         title_ar: "اسبح في أكاديمية", cta_en: "Browse", cta_ar: "تصفّح",
                         target: "academies" }.merge(attrs))
  end

  def form(attrs = {})
    { home_banner: { title_en: "Train with a coach", title_ar: "تمرّن مع مدرب", tag_en: "Padel", tag_ar: "بادل",
                     cta_en: "Find a coach", cta_ar: "اختار مدربك", target: "private_coaches", active: "1",
                     image: upload(jpeg(1600, 900)) }.merge(attrs) }
  end

  test "every page and action requires sign-in" do
    banner = make_banner
    get admin_home_banners_path
    assert_redirected_to "/admin/login"
    get new_admin_home_banner_path
    assert_redirected_to "/admin/login"
    get edit_admin_home_banner_path(banner)
    assert_redirected_to "/admin/login"
    get image_admin_home_banner_path(banner)
    assert_redirected_to "/admin/login"
    post admin_home_banners_path, params: form
    assert_redirected_to "/admin/login"
    patch admin_home_banner_path(banner), params: form
    assert_redirected_to "/admin/login"
    post toggle_admin_home_banner_path(banner)
    post move_up_admin_home_banner_path(banner)
    delete admin_home_banner_path(banner)
    assert_redirected_to "/admin/login"
    assert_equal 1, HomeBanner.count
    assert banner.reload.active
  end

  test "the list shows each banner with its status, and warns past 8 live" do
    sign_in
    make_banner(title_en: "Live one")
    make_banner(title_en: "Switched off", active: false)
    make_banner(title_en: "Later", starts_at: 2.days.from_now)
    get admin_home_banners_path
    assert_response :success
    assert_select "h1", "Home banners"
    assert_select ".banner-card", text: /Live one/
    assert_select ".pill.ok", "Live"
    assert_select ".pill.muted", "Off"
    assert_select ".pill.warn", "Scheduled"
    assert_select "img[src=?]", image_admin_home_banner_path(HomeBanner.find_by(title_en: "Live one"))
    assert_select "nav.side a.active", /Home banners/
    assert_no_match "Only the first 8", response.body

    8.times { make_banner } # 9 live
    get admin_home_banners_path
    assert_match "Only the first 8 show in the app", response.body
  end

  test "the photo route streams the stored file" do
    sign_in
    banner = make_banner(active: false)
    get image_admin_home_banner_path(banner)
    assert_response :success
    assert_equal "image/jpeg", response.media_type
    assert_equal jpeg(1600, 900), response.body.b
  end

  test "creating stores the photo and the banner, last in the order" do
    sign_in
    make_banner
    before = stored_keys
    post admin_home_banners_path, params: form
    banner = HomeBanner.order(:created_at).last
    assert_redirected_to admin_home_banners_path
    assert_equal "Train with a coach", banner.title_en
    assert_equal "بادل", banner.tag_ar
    assert_equal 2, banner.position
    assert_equal @admin.id, banner.created_by_admin_id
    assert_equal [ banner.image_key ], stored_keys - before
    assert_equal "image/jpeg", banner.image_mime
  end

  test "a banner for one coach saves that approved coach" do
    sign_in
    coach = Coach.create!(full_name: "Mona Adel", phone: uniq_phone, password_hash: "h", status: "approved")
    post admin_home_banners_path, params: form(target: "coach", target_coach_id: coach.id, target_provider_id: "")
    assert_equal coach.id, HomeBanner.last.target_id
  end

  test "the form lists only approved coaches and providers" do
    sign_in
    Coach.create!(full_name: "Approved Mona", phone: uniq_phone, password_hash: "h", status: "approved")
    Coach.create!(full_name: "Pending Sara", phone: uniq_phone, password_hash: "h", status: "pending_review")
    Provider.create!(name: "Sharks Academy", kind: "academy", status: "approved")
    Provider.create!(name: "Hidden Gym", kind: "gym", status: "rejected")
    get new_admin_home_banner_path
    assert_select "select#home_banner_target_coach_id option", text: "Approved Mona"
    assert_select "select#home_banner_target_coach_id option", text: "Pending Sara", count: 0
    assert_select "select#home_banner_target_provider_id option", text: "Sharks Academy (academy)"
    assert_select "select#home_banner_target_provider_id option", text: /Hidden Gym/, count: 0
  end

  test "an invalid form re-renders with the errors and stores nothing" do
    sign_in
    before = stored_keys
    post admin_home_banners_path, params: form(title_ar: "")
    assert_response :unprocessable_entity
    assert_match "Title ar can&#39;t be blank", response.body
    assert_equal before, stored_keys
    assert_equal 0, HomeBanner.count
  end

  test "a bad photo or no photo is refused on create" do
    sign_in
    post admin_home_banners_path, params: form(image: upload(jpeg(800, 450)))
    assert_response :unprocessable_entity
    assert_match "at least 1200 px wide", response.body
    post admin_home_banners_path, params: form(image: nil)
    assert_response :unprocessable_entity
    assert_match "Choose a photo", response.body
    assert_equal 0, HomeBanner.count
  end

  test "editing without a photo keeps the current one" do
    sign_in
    banner = make_banner
    patch admin_home_banner_path(banner), params: form(title_en: "New words", image: nil)
    assert_redirected_to admin_home_banners_path
    assert_equal "New words", banner.reload.title_en
    assert_equal jpeg(1600, 900), Storage.current.read(banner.image_key)
  end

  test "a new photo replaces the old file" do
    sign_in
    banner = make_banner
    old_key = banner.image_key
    patch admin_home_banner_path(banner), params: form(image: upload(png(2000, 1000), type: "image/png", name: "n.png"))
    banner.reload
    assert_not_equal old_key, banner.image_key
    assert_equal "image/png", banner.image_mime
    assert_raises(Storage::NotFound) { Storage.current.read(old_key) }
    assert_equal png(2000, 1000), Storage.current.read(banner.image_key)
  end

  test "a failed edit with a new photo keeps the old one and stores nothing" do
    sign_in
    banner = make_banner
    before = stored_keys
    patch admin_home_banner_path(banner), params: form(cta_en: "", image: upload(png(2000, 1000), type: "image/png"))
    assert_response :unprocessable_entity
    assert_equal before, stored_keys
    assert_equal jpeg(1600, 900), Storage.current.read(banner.reload.image_key)
  end

  test "an impossible date is a form error, not a crash" do
    sign_in
    post admin_home_banners_path, params: form(starts_at: "2026-13-45T00:00")
    assert_response :unprocessable_entity
    assert_match "Starts at isn&#39;t a real date", response.body
    assert_equal 0, HomeBanner.count
  end

  test "switch off and on" do
    sign_in
    banner = make_banner
    post toggle_admin_home_banner_path(banner)
    assert_redirected_to admin_home_banners_path
    assert_not banner.reload.active
    post toggle_admin_home_banner_path(banner)
    assert banner.reload.active
  end

  test "move up and down reorder the banners" do
    sign_in
    a = make_banner
    b = make_banner
    post move_up_admin_home_banner_path(b)
    assert_redirected_to admin_home_banners_path
    assert_equal [ b, a ], HomeBanner.ordered.to_a
    post move_down_admin_home_banner_path(b)
    assert_equal [ a, b ], HomeBanner.ordered.to_a
  end

  test "delete removes the banner and its photo" do
    sign_in
    banner = make_banner
    delete admin_home_banner_path(banner)
    assert_redirected_to admin_home_banners_path
    assert_not HomeBanner.exists?(banner.id)
    assert_raises(Storage::NotFound) { Storage.current.read(banner.image_key) }
  end

  test "creating a coach banner with a coach target succeeds" do
    sign_in
    post admin_home_banners_path, params: form(audience: "coach", target: "coach_packages")
    assert_redirected_to admin_home_banners_path
    banner = HomeBanner.last
    assert_equal "coach", banner.audience
    assert_equal "coach_packages", banner.target
    assert_nil banner.target_id
  end

  test "a coach banner with no button saves with empty button text" do
    sign_in
    post admin_home_banners_path, params: form(audience: "coach", target: "coach_none", cta_en: "", cta_ar: "")
    assert_redirected_to admin_home_banners_path
    assert_equal [ "", "" ], HomeBanner.last.then { [ _1.cta_en, _1.cta_ar ] }
  end

  test "a client target on a coach banner is refused" do
    sign_in
    post admin_home_banners_path, params: form(audience: "coach", target: "gyms")
    assert_response :unprocessable_entity
    assert_equal 0, HomeBanner.count
  end

  test "the list shows an audience column, filters by audience and counts live per audience" do
    sign_in
    make_banner(title_en: "For clients")
    make_banner(title_en: "For coaches", audience: "coach", target: "coach_none", cta_en: "", cta_ar: "")
    make_banner(title_en: "Coach off", audience: "coach", target: "coach_none", cta_en: "", cta_ar: "", active: false)
    get admin_home_banners_path
    assert_select ".banner-card .banner-aud", minimum: 1
    assert_select ".banner-card", text: /For clients/
    assert_select ".banner-card", text: /For coaches/
    assert_match "1 live for clients", response.body
    assert_match "1 live for coaches", response.body

    get admin_home_banners_path(audience: "coach")
    assert_select ".banner-card", text: /For coaches/
    assert_select ".banner-card", text: /For clients/, count: 0
    get admin_home_banners_path(audience: "client")
    assert_select ".banner-card", text: /For clients/
    assert_select ".banner-card", text: /For coaches/, count: 0
  end

  test "moving a coach banner leaves the client order alone" do
    sign_in
    c1 = make_banner
    c2 = make_banner
    k1 = make_banner(audience: "coach", target: "coach_none", cta_en: "", cta_ar: "")
    k2 = make_banner(audience: "coach", target: "coach_none", cta_en: "", cta_ar: "")
    post move_up_admin_home_banner_path(k2)
    assert_equal [ 1, 2 ], [ c1, c2 ].map { _1.reload.position }
    assert_equal [ 2, 1 ], [ k1, k2 ].map { _1.reload.position }
  end

  test "the banner form has the board's sections, audience chips and a save bar" do
    sign_in
    get new_admin_home_banner_path
    titles = css_select(".form-sec-label h2").map { _1.text.strip }
    assert_equal [ "Shown to", "Photo", "Words", "Where it goes", "When" ], titles
    assert_select ".chip-radio input[type=radio][name='home_banner[audience]']", 2
    assert_select ".switch-row input[type=checkbox][role=switch][name='home_banner[active]']"
    assert_select "[data-count-for=home_banner_title_en]", text: "0/60"
    assert_select ".save-bar button[type=submit]", text: /Save/
    assert_select ".save-bar a[href=?]", admin_home_banners_path, text: "Cancel"
  end

  test "the banner form previews the card, with the current photo when editing" do
    sign_in
    get new_admin_home_banner_path
    assert_select "#banner-preview .bp-photo img:not([src])"
    assert_select "#banner-preview .bp-title"
    banner = make_banner(tag_en: "Swim", tag_ar: "سباحة")
    get edit_admin_home_banner_path(banner)
    assert_select "#banner-preview .bp-photo img[src=?]", image_admin_home_banner_path(banner)
    assert_select "#banner-preview .bp-title", "Swim at an academy"
    assert_select "#banner-preview .bp-tag", "Swim"
    assert_select "#banner-preview .bp-cta", "Browse"
    assert_select "[data-count-for=home_banner_title_en]", text: "18/60"
  end
end

class Admin::HomeBannersBrowserFormsTest < ActionDispatch::IntegrationTest
  include BannerImages

  # Browsers can only POST: Rails forms send PATCH and DELETE as a hidden `_method` field.
  setup do
    AdminUser.create!(email: "team@coachna.app", name: "Team Lead", password: "Secret123")
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
    key = "home-banners/#{SecureRandom.uuid}.jpg"
    Storage.current.put(key, jpeg(1600, 900), mime_type: "image/jpeg")
    @banner = HomeBanner.create!(image_key: key, image_mime: "image/jpeg", title_en: "Old", title_ar: "قديم",
                                 cta_en: "Go", cta_ar: "روح", target: "academies")
  end

  test "the edit form's POST with _method=patch updates" do
    post admin_home_banner_path(@banner), params: { _method: "patch", home_banner: {
      title_en: "New", title_ar: "جديد", cta_en: "Go", cta_ar: "روح", target: "academies", active: "1" } }
    assert_redirected_to admin_home_banners_path
    assert_equal "New", @banner.reload.title_en
  end

  test "the delete button's POST with _method=delete deletes" do
    post admin_home_banner_path(@banner), params: { _method: "delete" }
    assert_redirected_to admin_home_banners_path
    assert_not HomeBanner.exists?(@banner.id)
  end
end

class AdminOnlyMethodOverrideTest < ActionDispatch::IntegrationTest
  test "outside /admin a form POST's _method is ignored" do
    post "/coach/auth/login", params: { _method: "delete", phone: "+201000000000", password: "x" }
    assert_not_equal 404, response.status
  end
end
