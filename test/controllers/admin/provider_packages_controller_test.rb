require "test_helper"

class Admin::ProviderPackagesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    @provider = create_provider("Captain Omar")
  end

  def sign_in
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  @@seq = 0
  def create_provider(name, kind: "trainer")
    @@seq += 1
    Admin::ProviderCreation.call(admin: @admin, params: {
      kind: kind, name: name, phone: format("10%08d", @@seq), country: "EG", sports: [ "padel" ],
      branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }, commission: "15"
    })
  end

  def valid(overrides = {})
    { name: "Padel x8", session_count: "8", booking_type: "private", party_size: "2",
      duration_days: "30", price_egp: "1200.50" }.merge(overrides)
  end

  def make_package(provider = @provider, **attrs)
    provider.provider_packages.create!({ name: "Basic", session_count: 4, booking_type: "group", party_size: nil,
                                         duration_days: 30, price_piastres: 25_000, sport_id: sport_id("padel") }.merge(attrs))
  end

  test "requires login" do
    get new_admin_provider_package_path(@provider)
    assert_redirected_to admin_login_path
  end

  test "create a private package" do
    sign_in
    get new_admin_provider_package_path(@provider)
    assert_response :ok
    assert_difference -> { @provider.provider_packages.count }, 1 do
      post admin_provider_packages_path(@provider), params: { package: valid }
    end
    assert_redirected_to admin_provider_tab_path(@provider, "packages")
    assert_equal "Package added. There are no private times yet, so clients can't book it until you add some.", flash[:notice]
    pk = @provider.provider_packages.find_by!(name: "Padel x8")
    assert_equal [ 8, "private", 2, 30, 120_050 ], [ pk.session_count, pk.booking_type, pk.party_size, pk.duration_days, pk.price_piastres ]
  end

  test "create a group package ignores party size" do
    sign_in
    post admin_provider_packages_path(@provider), params: { package: valid(booking_type: "group", party_size: "2") }
    assert_redirected_to admin_provider_tab_path(@provider, "packages")
    pk = @provider.provider_packages.find_by!(name: "Padel x8")
    assert_equal "group", pk.booking_type
    assert_nil pk.party_size
  end

  test "bad price is refused" do
    sign_in
    [ "0", "-1", "abc", "" ].each do |price|
      assert_no_difference -> { ProviderPackage.count } do
        post admin_provider_packages_path(@provider), params: { package: valid(price_egp: price) }
      end
      assert_response :unprocessable_entity
      assert_includes response.body, "Price must be between EGP 0.01 and EGP 1,000,000."
    end
  end

  test "private package needs party size 1-3" do
    sign_in
    assert_no_difference -> { ProviderPackage.count } do
      post admin_provider_packages_path(@provider), params: { package: valid(party_size: "4") }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Padel x8"
  end

  test "edit prefills EGP and update saves" do
    sign_in
    pk = make_package
    get edit_admin_provider_package_path(@provider, pk)
    assert_response :ok
    assert_includes response.body, 'value="250"'

    patch admin_provider_package_path(@provider, pk), params: { package: valid(name: "Renamed", booking_type: "group", price_egp: "300.5") }
    assert_redirected_to admin_provider_tab_path(@provider, "packages")
    assert_equal "Package saved. There are no group times yet, so clients can't book it until you add some.", flash[:notice]
    assert_equal [ "Renamed", 30_050 ], [ pk.reload.name, pk.price_piastres ]
  end

  test "archive archives and hides edit" do
    sign_in
    pk = make_package
    post archive_admin_provider_package_path(@provider, pk)
    assert_redirected_to admin_provider_tab_path(@provider, "packages")
    assert_equal "Package archived.", flash[:notice]
    assert_not_nil pk.reload.archived_at

    get edit_admin_provider_package_path(@provider, pk)
    assert_redirected_to admin_provider_tab_path(@provider, "packages")
    assert_equal "Package not found.", flash[:alert]
    post archive_admin_provider_package_path(@provider, pk)
    assert_equal "Package not found.", flash[:alert]
  end

  test "another provider's package is not found" do
    sign_in
    other = create_provider("Other Coach")
    pk = make_package(other)
    get edit_admin_provider_package_path(@provider, pk)
    assert_equal "Package not found.", flash[:alert]
    patch admin_provider_package_path(@provider, pk), params: { package: valid }
    assert_equal "Package not found.", flash[:alert]
    post archive_admin_provider_package_path(@provider, pk)
    assert_equal "Package not found.", flash[:alert]
    assert_equal [ "Basic", nil ], [ pk.reload.name, pk.archived_at ]
  end

  test "rejected or deactivated provider cannot be edited" do
    sign_in
    pk = make_package
    { "rejected" => "This private coach is rejected and can't be edited.",
      "deactivated" => "This private coach is deactivated and can't be edited." }.each do |status, message|
      @provider.update_columns(status: status)
      get new_admin_provider_package_path(@provider)
      assert_redirected_to admin_provider_tab_path(@provider, "packages")
      assert_equal message, flash[:alert]
      assert_no_difference -> { ProviderPackage.count } do
        post admin_provider_packages_path(@provider), params: { package: valid }
      end
      assert_equal message, flash[:alert]
      get edit_admin_provider_package_path(@provider, pk)
      assert_equal message, flash[:alert]
      patch admin_provider_package_path(@provider, pk), params: { package: valid }
      assert_equal message, flash[:alert]
      post archive_admin_provider_package_path(@provider, pk)
      assert_equal message, flash[:alert]
      assert_nil pk.reload.archived_at
    end
  end

  test "show page lists packages with the empty state" do
    sign_in
    get admin_provider_tab_path(@provider, "packages")
    assert_includes response.body, "No packages yet — clients can't book until there is one."
    assert_includes response.body, "Add package"

    pk = make_package(name: "Private pack", booking_type: "private", party_size: 2, session_count: 8)
    old = make_package(name: "Old pack")
    old.update!(archived_at: Time.current)
    get admin_provider_tab_path(@provider, "packages")
    assert_includes response.body, "8 sessions · private (party 2)"
    assert_includes response.body, "EGP 250.00"
    assert_includes response.body, "Archived"
    assert_includes response.body, edit_admin_provider_package_path(@provider, pk)
    assert_includes response.body, archive_admin_provider_package_path(@provider, pk)
    assert_not_includes response.body, edit_admin_provider_package_path(@provider, old)
    assert response.body.index("Private pack") < response.body.index("Old pack")

    @provider.update_columns(status: "deactivated")
    get admin_provider_path(@provider)
    assert_not_includes response.body, "Add package"
    assert_not_includes response.body, edit_admin_provider_package_path(@provider, pk)
  end

  test "archive button confirms, warning when it is the last active package" do
    sign_in
    only = make_package(name: "Only")
    get admin_provider_tab_path(@provider, "packages")
    assert_includes response.body, "Archive the last package? Clients won&#39;t be able to book this coach until a new package is added."
    second = make_package(name: "Second")
    get admin_provider_tab_path(@provider, "packages")
    assert_includes response.body, "Archive this package? Clients can&#39;t buy it after this."
    assert_not_includes response.body, "Archive the last package?"
    only.update!(archived_at: Time.current)
    second.update!(archived_at: Time.current)
    get admin_provider_tab_path(@provider, "packages")
    assert_includes response.body, "No packages yet — clients can't book until there is one."
    assert_includes response.body, "Only"
  end

  test "show lists packages in creation order" do
    sign_in
    make_package(name: "Zeta first", created_at: 3.days.ago)
    make_package(name: "Alpha second", created_at: 2.days.ago)
    get admin_provider_tab_path(@provider, "packages")
    assert response.body.index("Zeta first") < response.body.index("Alpha second")
  end

  test "update refuses changing the booking type with active subscribers" do
    sign_in
    pk = make_package
    client = Client.create!(full_name: "Cl", phone: "+201000000777", password_hash: "h", status: "active")
    Subscription.create!(client: client, provider_id: @provider.id, provider_package_id: pk.id, partner_type: "gym",
                         status: "active", price_piastres: 25_000, commission_percent: 10, commission_piastres: 2_500,
                         starts_at: Time.current, ends_at: 30.days.from_now, sport_id: sport_id("padel"))
    patch admin_provider_package_path(@provider, pk), params: { package: valid(booking_type: "private", party_size: "2") }
    assert_response :unprocessable_entity
    assert_includes response.body, "This package has active subscribers, so its type can&#39;t change."
    assert_equal "group", pk.reload.booking_type
    patch admin_provider_package_path(@provider, pk), params: { package: valid(booking_type: "group", party_size: "", name: "Renamed") }
    assert_equal "Renamed", pk.reload.name
  end

  test "a subscriber whose package ran out doesn't lock its type" do
    sign_in
    pk = make_package
    client = Client.create!(full_name: "Cl", phone: "+201000000778", password_hash: "h", status: "active")
    Subscription.create!(client: client, provider_id: @provider.id, provider_package_id: pk.id, partner_type: "training", status: "active",
                         price_piastres: 25_000, commission_percent: 10, commission_piastres: 2_500, starts_at: 40.days.ago, ends_at: 1.day.ago,
                         sport_id: sport_id("padel"))
    patch admin_provider_package_path(@provider, pk), params: { package: valid(booking_type: "private", party_size: "2") }
    assert_equal "private", pk.reload.booking_type
  end

  test "a huge session count is a form error, not a 500" do
    sign_in
    assert_no_difference -> { ProviderPackage.count } do
      post admin_provider_packages_path(@provider), params: { package: valid(session_count: "99999999999") }
    end
    assert_response :unprocessable_entity
    pk = make_package
    patch admin_provider_package_path(@provider, pk), params: { package: valid(session_count: "99999999999") }
    assert_response :unprocessable_entity
  end

  # --- timetable fit ---

  def fit_branches
    main = @provider.branches.sole
    main.update!(name: "Maadi")
    dojo = Branch.create!(provider: @provider, name: "Rehab dojo", status: "active")
    [ main, dojo ]
  end

  def add_rule(branch, weekday, kind: "private")
    AvailabilityRule.create!(provider: @provider, branch: branch, kind: kind, weekday: weekday, start_time: "10:00",
                             end_time: "11:00", capacity: (kind == "group" ? 5 : nil), published: true, sport_id: sport_id("padel"))
  end

  test "create that fits no branch is refused with how to fix it and keeps the typed values" do
    sign_in
    _main, dojo = fit_branches
    [ 0, 2 ].each { add_rule(dojo, _1) }
    assert_no_difference -> { ProviderPackage.count } do
      post admin_provider_packages_path(@provider), params: { package: valid(session_count: "12", name: "Typed name") }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "12 sessions don&#39;t fit in 30 days at any branch (Rehab dojo: at most 9). " \
                                   "Use fewer sessions, a longer duration, or add weekly times."
    assert_includes response.body, "Typed name"
  end

  test "several non-fitting branches are joined" do
    sign_in
    main, dojo = fit_branches
    [ 0, 2 ].each { add_rule(dojo, _1) }
    add_rule(main, 0)
    post admin_provider_packages_path(@provider), params: { package: valid(session_count: "12") }
    assert_response :unprocessable_entity
    assert_includes response.body, "(Maadi: at most 5; Rehab dojo: at most 9)"
  end

  test "create that fits at some branches saves with a notice naming the others" do
    sign_in
    main, dojo = fit_branches
    [ 0, 2, 4 ].each { add_rule(main, _1) }
    [ 0, 2 ].each { add_rule(dojo, _1) }
    assert_difference -> { ProviderPackage.count }, 1 do
      post admin_provider_packages_path(@provider), params: { package: valid(session_count: "12") }
    end
    assert_redirected_to admin_provider_tab_path(@provider, "packages")
    assert_equal "Package added. It won't fit at Rehab dojo: at most 9 sessions in 30 days.", flash[:notice]
  end

  test "create with no times of its type saves with a notice, and so does an update" do
    sign_in
    post admin_provider_packages_path(@provider), params: { package: valid }
    assert_equal "Package added. There are no private times yet, so clients can't book it until you add some.", flash[:notice]
    pk = @provider.provider_packages.find_by!(name: "Padel x8")
    patch admin_provider_package_path(@provider, pk), params: { package: valid(session_count: "6") }
    assert_equal "Package saved. There are no private times yet, so clients can't book it until you add some.", flash[:notice]
  end

  test "a rename of a package that fits nowhere is not refused" do
    sign_in
    main, = fit_branches
    add_rule(main, 0)
    pk = make_package(session_count: 12, booking_type: "private", party_size: 1)
    patch admin_provider_package_path(@provider, pk), params: { package: valid(session_count: "12", name: "Renamed") }
    assert_redirected_to admin_provider_tab_path(@provider, "packages")
    assert_equal "Renamed", pk.reload.name
  end

  test "an update that changes sessions to a count that does not fit is refused" do
    sign_in
    main, = fit_branches
    add_rule(main, 0)
    pk = make_package(session_count: 4, booking_type: "private", party_size: 1)
    patch admin_provider_package_path(@provider, pk), params: { package: valid(session_count: "12") }
    assert_response :unprocessable_entity
    assert_equal 4, pk.reload.session_count
  end

  test "the provider page marks a package that does not fit everywhere" do
    sign_in
    main, dojo = fit_branches
    [ 0, 2, 4 ].each { add_rule(main, _1) }
    [ 0, 2 ].each { add_rule(dojo, _1) }
    make_package(session_count: 12, booking_type: "private", party_size: 1)
    other = Branch.create!(provider: @provider, name: "Nasr City", status: "active")
    get admin_provider_tab_path(@provider, "packages")
    assert_response :success
    assert_includes response.body, "Fits at Maadi"
    assert_includes response.body, "Rehab dojo: only 9 fit"
    assert_includes response.body, "#{other.name}: no private times yet"
  end

  test "the provider page makes the same rules, branches and providers queries for 1 package or 5" do
    sign_in
    main, = fit_branches
    [ 0, 2, 4 ].each { add_rule(main, _1) }
    counts = lambda do
      c = Hash.new(0)
      counter = ->(*, payload) { payload[:sql].scan(/FROM "(availability_rules|branches|providers)"/) { c[$1] += 1 } }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get admin_provider_path(@provider) }
      assert_response :success
      c
    end
    make_package(session_count: 12, booking_type: "private", party_size: 1)
    one = counts.call
    [ [ "group", 10, 30 ], [ "private", 20, 45 ], [ "group", 8, 14 ], [ "private", 6, 60 ] ].each do |type, n, days|
      make_package(session_count: n, booking_type: type, party_size: (1 if type == "private"), duration_days: days)
    end
    assert_equal one, counts.call
  end

  test "a hostile branch name is escaped on the provider page and in the refusal" do
    sign_in
    _main, dojo = fit_branches
    dojo.update!(name: "<b>x</b>")
    [ 0, 2 ].each { add_rule(dojo, _1) }
    post admin_provider_packages_path(@provider), params: { package: valid(session_count: "12") }
    assert_response :unprocessable_entity
    assert_includes response.body, "&lt;b&gt;x&lt;/b&gt;: at most 9"
    assert_not_includes response.body, "<b>x</b>"
    make_package(session_count: 4, booking_type: "private", party_size: 1)
    get admin_provider_tab_path(@provider, "packages")
    assert_includes response.body, "&lt;b&gt;x&lt;/b&gt;"
    assert_not_includes response.body, "<b>x</b>"
  end

  test "the refusal doesn't suggest a longer duration when even 8 weeks wouldn't hold the sessions" do
    sign_in
    _main, dojo = fit_branches
    [ 0, 2 ].each { add_rule(dojo, _1) }
    post admin_provider_packages_path(@provider), params: { package: valid(session_count: "30") }
    assert_response :unprocessable_entity
    assert_includes response.body, "Use fewer sessions or add weekly times. Clients can book up to 8 weeks ahead, " \
                                   "so a longer package won&#39;t help."
    assert_not_includes response.body, "a longer duration"
  end

  test "the provider page warns, naming the packages, when one fits nowhere, and not for partial fits" do
    sign_in
    main, dojo = fit_branches
    [ 0, 2, 4 ].each { add_rule(main, _1) }
    [ 0, 2 ].each { add_rule(dojo, _1) }
    make_package(name: "Fits somewhere", session_count: 12, booking_type: "private", party_size: 1)
    get admin_provider_path(@provider)
    assert_not_includes response.body, "data-package-fit-warning"
    make_package(name: "Too big", session_count: 40, booking_type: "private", party_size: 1)
    get admin_provider_path(@provider)
    assert_includes response.body, "data-package-fit-warning"
    assert_includes response.body, "A package doesn't fit the weekly times at any branch, so clients can't use all its sessions."
    warning = response.body[/data-package-fit-warning>(.*?)<\/div>/m, 1]
    assert_includes warning, "Too big"
    assert_not_includes warning, "Fits somewhere"
  end

  test "a pending provider's review warning says a package doesn't fit" do
    sign_in
    main, = fit_branches
    add_rule(main, 0)
    @provider.update!(status: "pending_review", profile_submitted_at: Time.current)
    make_package(session_count: 12, booking_type: "private", party_size: 1)
    get admin_provider_path(@provider)
    assert_includes response.body, "a package doesn&#39;t fit the weekly times"
  end

  test "the package form is grouped in sections, with booking type as chips" do
    sign_in
    get new_admin_provider_package_path(@provider)
    assert_select "nav.prov-tabs a.on", "Packages"
    assert_select ".form-sec", 3
    assert_select ".form-sec input[type=radio][name='package[booking_type]']", 2
    assert_select ".form-sec input[type=radio][name='package[booking_type]'][value=group][checked]"
  end
end
