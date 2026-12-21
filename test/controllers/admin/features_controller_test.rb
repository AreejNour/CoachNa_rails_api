require "test_helper"

class Admin::FeaturesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team Lead", password: "Secret123")
    switch_features(off: %w[gyms nutrition meal_calcs])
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

  test "the page shows the five features, what is on, and who changed it" do
    sign_in
    switch("gyms", "1")
    get "/admin/features"

    assert_response :ok
    assert_select "#features tbody tr", 5
    assert_equal [ "Academies", "Private coaches", "Gyms", "Nutrition", "Meal calculations" ], css_select("#features tbody .name").map(&:text)
    assert_equal %w[On On On Off Off], css_select("#features tbody .pill").map(&:text)
    assert_select "#features tbody tr:nth-child(3)", /Team Lead/
    assert_select "nav.side a.active", /Features/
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

  test "the page lists the 11 sports, all shown when nothing was changed" do
    AppSport.delete_all
    sign_in
    get "/admin/features"

    assert_response :ok
    assert_select "#sports h2", /Sports shown to clients/
    assert_equal [ "Football", "Swimming", "Tennis", "Padel", "Basketball", "Volleyball", "Martial arts", "Gymnastics",
                   "Athletics", "Fitness & strength", "Yoga" ], css_select("#sports tbody .name").map(&:text)
    assert_equal [ "Shown" ] * 11, css_select("#sports tbody .pill").map(&:text)
  end

  test "hiding a sport and showing it again" do
    sign_in
    switch_sport("padel", "0")
    assert_redirected_to "/admin/features"
    assert_equal "Padel hidden from clients. The app follows within a minute.", flash[:notice]
    sport = AppSport.find("padel")
    assert_not sport.shown
    assert_equal @admin.id, sport.updated_by_admin_id

    get "/admin/features"
    assert_equal "Hidden", css_select("#sports tbody .pill")[3].text
    assert_select "#sports tbody tr:nth-child(4)", /Team Lead/

    switch_sport("padel", "1")
    assert_equal "Padel shown to clients. The app follows within a minute.", flash[:notice]
    assert AppSport.find("padel").shown
  end

  test "refuses an unknown sport or value, and a signed-out admin, changing nothing" do
    AppSport.delete_all
    switch_sport("padel", "0")
    assert_redirected_to "/admin/login"
    sign_in
    switch_sport("chess", "0")
    assert_response :not_found
    [ nil, "", "no", [ "0" ] ].each do |value|
      switch_sport("padel", value)
      assert_response :bad_request
    end
    assert_equal 0, AppSport.count
  end
end
