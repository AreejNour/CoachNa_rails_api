require "test_helper"

class Admin::FeaturesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team Lead", password: "Secret123")
    switch_features(off: %w[gyms nutrition meal_calcs healthy_food])
  end

  def sign_in = post("/admin/login", params: { email: "team@coachna.app", password: "Secret123" })
  def switch(key, value) = patch("/admin/features/#{key}", params: { enabled: value })
  def switch_sport(sport, value) = patch("/admin/features/sports/#{sport}", params: { enabled: value })

  test "the page and the switch require sign-in" do
    get "/admin/features"
    assert_redirected_to "/admin/login"
    switch("gyms", "1")
    assert_redirected_to "/admin/login"
    assert_not AppFeature.enabled?("gyms")
  end

  test "the page shows the six features, what is on, and who changed it" do
    sign_in
    switch("gyms", "1")
    get "/admin/features"

    assert_response :ok
    assert_select "#features tbody tr", 6
    assert_equal [ "Academies", "Private coaches", "Gyms", "Nutrition", "Meal calculations", "Healthy food" ], css_select("#features tbody .name").map(&:text)
    assert_equal %w[On On On Off Off Off], css_select("#features tbody .pill").map(&:text)
    assert_select "#features tbody tr:nth-child(3)", /Team Lead/
    assert_select "nav.side a.active", /Features/
    assert_equal %w[true true true false false false], css_select("#features tbody button[role=switch]").map { _1["aria-checked"] }
    assert_select "#features button.switch.on[aria-label='Turn off Academies']"
  end

  test "a switch sets what was asked for, also when clicked twice" do
    sign_in
    2.times do
      switch("nutrition", "1")
      assert_redirected_to "/admin/features"
      assert AppFeature.enabled?("nutrition")
    end
    assert_equal @admin.id, AppFeature.find("nutrition").updated_by_admin_id
    switch("nutrition", "0")
    assert_not AppFeature.enabled?("nutrition")
    assert AppFeature.enabled?("academies")
  end

  test "a missing row counts as off and is created" do
    AppFeature.delete("gyms")
    sign_in
    get "/admin/features"
    assert_equal "Off", css_select("#features tbody .pill")[2].text
    switch("gyms", "1")
    assert AppFeature.enabled?("gyms")
  end

  test "refuses an unknown feature or value and changes nothing" do
    sign_in
    switch("food", "1")
    assert_response :not_found
    [ nil, "", "yes", [ "1" ] ].each do |value|
      switch("academies", value)
      assert_response :bad_request
    end
    assert AppFeature.enabled?("academies")
  end

  test "an admin still opens the coach and academy pages with everything off" do
    switch_features(off: AppFeature::KEYS)
    sign_in
    %w[/admin/coaches /admin/coaches/new /admin/providers /admin/providers/new].each do |path|
      get path
      assert_response :ok
    end
  end

  def padel = Sport.find_by!(key: "padel")

  test "the Features page has no sports table, only a link to the Sports page" do
    sign_in
    get "/admin/features"

    assert_response :ok
    assert_select "#sports tbody", 0
    assert_select "#sports a[href='/admin/sports'] svg use"
    assert_select "#sports .card-head h2"
    assert_select "#sports .card-body.pad a"
  end

  test "hiding a sport sets sports.shown, and showing it again" do
    sign_in
    switch_sport("padel", "0")
    assert_redirected_to "/admin/features"
    assert_equal "Padel hidden from clients. The app follows within a minute.", flash[:notice]
    assert_not padel.shown
    assert_equal @admin.id, padel.updated_by_admin_id
    assert_equal 1, Sport.where(shown: false).count

    get "/admin/sports"
    assert_equal "Hidden", css_select("tr[data-sport=padel] .pill").first.text

    patch "/admin/features/sports/padel", params: { enabled: "1", return_to: "/admin/sports/padel" }
    assert_redirected_to "/admin/sports/padel"
    assert_equal "Padel shown to clients. The app follows within a minute.", flash[:notice]
    assert padel.shown
  end

  test "refuses an unknown sport or value, and a signed-out admin, changing nothing" do
    switch_sport("padel", "0")
    assert_redirected_to "/admin/login"
    sign_in
    switch_sport("chess", "0")
    assert_response :not_found
    [ nil, "", "no", [ "0" ] ].each do |value|
      switch_sport("padel", value)
      assert_response :bad_request
    end
    assert_equal 0, Sport.where(shown: false).count
    assert_nil padel.updated_by_admin_id
  end
end
