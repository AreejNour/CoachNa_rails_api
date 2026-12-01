require "test_helper"

class Admin::CoachPackagesControllerTest < ActionDispatch::IntegrationTest
  @@seq = 0

  setup do
    AdminUser.create!(email: "team@coachna.app", name: "Team Lead", password: "Secret123")
    @coach = make_coach("Mona Coach")
    @other = make_coach("Other Coach")
  end

  def make_coach(name)
    @@seq += 1
    Coach.create!(full_name: name, phone: format("+20125%07d", @@seq), password_hash: "h", status: "approved")
  end

  def sign_in
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  def make_package(coach, name: "Gold", active: true, price: 90_000)
    CoachPackage.create!(coach: coach, name: name, price_piastres: price, duration_days: 30,
                         includes: [ "Plan" ], is_active: active)
  end

  def valid(attrs = {})
    { package: { name: "Silver", description: "Nice", price_egp: "450.50", duration_days: "30",
                 includes: "Weekly plan\nChat" }.merge(attrs) }
  end

  def pushes
    OutboxMessage.where(kind: "push").order(:created_at)
  end

  test "requires sign-in" do
    get "/admin/coaches/#{@coach.id}/packages/new"
    assert_redirected_to "/admin/login"
  end

  test "tab lists active packages first, then off ones, with EGP price" do
    sign_in
    make_package(@coach, name: "Old One", active: false)
    make_package(@coach, name: "Live One", price: 123_450)
    make_package(@other, name: "Not Mine")
    get "/admin/coaches/#{@coach.id}?tab=packages"
    assert_response :success
    assert_operator response.body.index("Live One"), :<, response.body.index("Old One")
    assert_includes response.body, "EGP 1,234.50"
    assert_not_includes response.body, "Not Mine"
    assert_includes response.body, "Turn on"
    assert_includes response.body, "Turn off"
  end

  test "create saves piastres, notifies once" do
    sign_in
    assert_difference -> { @coach.coach_packages.count }, 1 do
      post "/admin/coaches/#{@coach.id}/packages", params: valid
    end
    assert_redirected_to "/admin/coaches/#{@coach.id}?tab=packages"
    assert_equal "Package saved.", flash[:notice]
    pkg = @coach.coach_packages.last
    assert_equal 45_050, pkg.price_piastres
    assert_equal [ "Weekly plan", "Chat" ], pkg.includes
    push = pushes.sole
    assert_equal({ "ar" => "CoachNa", "en" => "CoachNa" }, push.payload["title"])
    assert_equal "CoachNa updated your packages", push.payload["body"]["en"]
    assert_equal "packages", push.payload["data"]["adminUpdate"]
    assert_equal "coach_home", push.payload["data"]["screen"]
    assert_equal({ "type" => "coach", "id" => @coach.id }, push.payload["recipient"])
  end

  test "invalid input re-renders with errors and no 500" do
    sign_in
    [ { price_egp: "0" }, { duration_days: "366" }, { includes: (1..21).map { |i| "i#{i}" }.join("\n") },
      { name: "" }, { price_egp: "abc" }, { duration_days: "x" }, { includes: "" } ].each do |bad|
      assert_no_difference -> { CoachPackage.count } do
        post "/admin/coaches/#{@coach.id}/packages", params: valid(bad)
      end
      assert_response :unprocessable_entity, bad.inspect
      assert_includes response.body, "Check the values"
    end
    assert_equal 0, pushes.count
  end

  test "edit and update own package" do
    sign_in
    pkg = make_package(@coach)
    get "/admin/coaches/#{@coach.id}/packages/#{pkg.id}/edit"
    assert_response :success
    assert_includes response.body, "900"
    patch "/admin/coaches/#{@coach.id}/packages/#{pkg.id}", params: valid(name: "Platinum")
    assert_redirected_to "/admin/coaches/#{@coach.id}?tab=packages"
    assert_equal "Platinum", pkg.reload.name
    patch "/admin/coaches/#{@coach.id}/packages/#{pkg.id}", params: valid(price_egp: "0")
    assert_response :unprocessable_entity
    assert_equal "Platinum", pkg.reload.name
  end

  test "editing an off package saves and keeps it off" do
    sign_in
    pkg = make_package(@coach, active: false)
    patch "/admin/coaches/#{@coach.id}/packages/#{pkg.id}", params: valid(name: "Renamed")
    assert_redirected_to "/admin/coaches/#{@coach.id}?tab=packages"
    assert_equal "Renamed", pkg.reload.name
    assert_not pkg.is_active
  end

  test "non-finite or absurd prices and a scalar package param are form errors" do
    sign_in
    [ "NaN", "Infinity", "1e999999999" ].each do |bad|
      post "/admin/coaches/#{@coach.id}/packages", params: valid(price_egp: bad)
      assert_response :unprocessable_entity, bad
    end
    post "/admin/coaches/#{@coach.id}/packages", params: { package: "x" }
    assert_response :unprocessable_entity
    assert_equal 0, CoachPackage.count
  end

  test "turning on an already-on package changes nothing and sends no push" do
    sign_in
    pkg = make_package(@coach)
    post "/admin/coaches/#{@coach.id}/packages/#{pkg.id}/reactivate"
    assert_equal 0, pushes.count

    off = make_package(@coach, name: "Off One")
    off.update!(is_active: false)
    post "/admin/coaches/#{@coach.id}/packages/#{off.id}/reactivate"
    assert off.reload.is_active
    assert_equal 1, pushes.count
  end

  test "another coach's package is refused" do
    sign_in
    foreign = make_package(@other, name: "Theirs")
    get "/admin/coaches/#{@coach.id}/packages/#{foreign.id}/edit"
    assert_redirected_to "/admin/coaches/#{@coach.id}?tab=packages"
    assert_equal "Package not found.", flash[:alert]
    patch "/admin/coaches/#{@coach.id}/packages/#{foreign.id}", params: valid(name: "Hacked")
    assert_equal "Package not found.", flash[:alert]
    post "/admin/coaches/#{@coach.id}/packages/#{foreign.id}/deactivate"
    assert_equal "Package not found.", flash[:alert]
    assert_equal "Theirs", foreign.reload.name
    assert foreign.is_active
    assert_equal 0, pushes.count
  end

  test "turn off and turn on" do
    sign_in
    pkg = make_package(@coach)
    post "/admin/coaches/#{@coach.id}/packages/#{pkg.id}/deactivate"
    assert_equal "Package turned off.", flash[:notice]
    assert_not pkg.reload.is_active
    post "/admin/coaches/#{@coach.id}/packages/#{pkg.id}/reactivate"
    assert_equal "Package turned on.", flash[:notice]
    assert pkg.reload.is_active
  end

  test "five edits in a row send one push; again after ten minutes" do
    sign_in
    pkg = make_package(@coach)
    5.times { |i| patch "/admin/coaches/#{@coach.id}/packages/#{pkg.id}", params: valid(name: "N#{i}") }
    assert_equal 1, pushes.count
    travel 9.minutes do
      patch "/admin/coaches/#{@coach.id}/packages/#{pkg.id}", params: valid(name: "Later")
      assert_equal 1, pushes.count
    end
    travel 11.minutes do
      patch "/admin/coaches/#{@coach.id}/packages/#{pkg.id}", params: valid(name: "Much later")
      assert_equal 2, pushes.count
    end
  end

  test "throttle is per coach" do
    sign_in
    post "/admin/coaches/#{@coach.id}/packages", params: valid
    post "/admin/coaches/#{@other.id}/packages", params: valid
    assert_equal 2, pushes.count
  end

  test "coach-app list still hides off packages" do
    make_package(@coach, name: "Off", active: false)
    live = make_package(@coach, name: "On")
    assert_equal [ live.id ], CoachApp::Packages.list(@coach).map(&:id)
    assert_raises(ApiError) { CoachApp::Packages.find_owned!(@coach, CoachPackage.find_by(name: "Off").id) }
  end
end
