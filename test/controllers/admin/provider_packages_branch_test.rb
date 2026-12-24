require "test_helper"

# Packages per branch, M4 Task 4: in branch mode the admin's Packages tab shows each package's branch with branch chips, and
# the package form chooses the branch with the coach app's rules (PackageParams.branch_id, fixed once sold, lock L1).
class Admin::ProviderPackagesBranchTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "pkgbr@coachna.app", name: "Team", password: "Secret123")
    post "/admin/login", params: { email: "pkgbr@coachna.app", password: "Secret123" }
    @academy = create_provider("Nile Swim", kind: "academy")
    @zayed = @academy.branches.sole
    @maadi = @academy.branches.create!(name: "Maadi", status: "active", governorate: "cairo", area: "maadi")
  end

  @@seq = 0
  def create_provider(name, kind: "trainer")
    @@seq += 1
    Admin::ProviderCreation.call(admin: @admin, params: {
      kind: kind, name: name, phone: format("15%08d", 7000 + @@seq), country: "EG", sports: [ "padel" ], owner_sports: [ "padel" ],
      owner_name: "Owner #{@@seq}",
      branches: { "0" => { name: "Zayed", governorate: "giza", area: "sheikh_zayed" } }, commission: "15"
    })
  end

  def branch_mode! = @academy.update_columns(packages_by: "branch")

  def make_package(**attrs)
    @academy.provider_packages.create!({ name: "Basic", session_count: 4, booking_type: "group", duration_days: 30,
                                         price_piastres: 25_000, sport_id: sport_id("padel") }.merge(attrs))
  end

  def sell(pkg)
    client = Client.create!(full_name: "Buyer", phone: "+20100000#{format('%04d', 1000 + @@seq)}", password_hash: "h", status: "active")
    Subscription.create!(client: client, provider_id: @academy.id, provider_package_id: pkg.id, partner_type: "training",
                         status: "active", price_piastres: 25_000, commission_percent: 10, commission_piastres: 2_500,
                         starts_at: Time.current, ends_at: 30.days.from_now, sport_id: sport_id("padel"))
  end

  def form(overrides = {})
    { name: "Padel x8", session_count: "8", booking_type: "group", duration_days: "30", price_egp: "1200" }.merge(overrides)
  end

  # Like swap_method, keeping the block (PackageBranchLock.locked yields).
  def wrap_locked(around)
    original = ProviderApp::PackageBranchLock.method(:locked)
    ProviderApp::PackageBranchLock.define_singleton_method(:locked) { |provider, &blk| around.call(original, provider, blk) }
    yield
  ensure
    ProviderApp::PackageBranchLock.define_singleton_method(:locked, original)
  end

  def queries
    count = 0
    sub = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, p| count += 1 unless p[:name].in?(%w[SCHEMA TRANSACTION]) }
    yield
    count
  ensure
    ActiveSupport::Notifications.unsubscribe(sub)
  end

  test "branch mode: the list shows each package's branch and chips for All and each active branch" do
    branch_mode!
    @academy.branches.create!(name: "Closed", status: "hidden", governorate: "cairo", area: "maadi")
    make_package(name: "Zayed pack", branch_id: @zayed.id)
    make_package(name: "Maadi pack", branch_id: @maadi.id)
    get admin_provider_tab_path(@academy, "packages")
    assert_select ".lf-chips[aria-label=Branch] .lf-chip", 3
    assert_select ".lf-chips .lf-chip.on", "All"
    assert_select ".lf-chips .lf-chip[href=?]", admin_provider_tab_path(@academy, "packages", branch: @maadi.id), "Maadi"
    assert_select ".lf-chips .lf-chip", text: "Closed", count: 0
    assert_select "dl.kv", text: /Zayed pack.*Branch\s*Zayed/m
    assert_select "dl.kv", text: /Maadi pack.*Branch\s*Maadi/m
    assert_select "a[href=?]", new_admin_provider_package_path(@academy), text: /Add package/

    get admin_provider_tab_path(@academy, "packages", branch: @maadi.id)
    assert_select ".lf-chips .lf-chip.on", "Maadi"
    assert_includes response.body, "Maadi pack"
    assert_not_includes response.body, "Zayed pack"
    assert_select "a[href=?]", new_admin_provider_package_path(@academy, branch: @maadi.id), text: /Add package for Maadi/
  end

  test "branch mode: the list sends the same number of queries for one package and for five" do
    branch_mode!
    make_package(branch_id: @zayed.id)
    get admin_provider_tab_path(@academy, "packages")
    one = queries { get admin_provider_tab_path(@academy, "packages") }
    4.times { |i| make_package(name: "P#{i}", branch_id: i.even? ? @maadi.id : @zayed.id) }
    five = queries { get admin_provider_tab_path(@academy, "packages") }
    assert_equal one, five
  end

  test "branch mode: Add package for a branch preselects it; the branch comes first, as chips of active branches" do
    branch_mode!
    @academy.branches.create!(name: "Closed", status: "hidden", governorate: "cairo", area: "maadi")
    get new_admin_provider_package_path(@academy, branch: @maadi.id)
    assert_response :ok
    assert_select "form fieldset[data-branch-field]" do
      assert_select "legend", "Branch"
      assert_select ".chip-radio input[type=radio][name='package[branch_id]']", 2
      assert_select ".chip-radio input[name='package[branch_id]'][value=?][checked][required]", @maadi.id
      assert_select ".chip-radio input[name='package[branch_id]'][value=?]:not([checked])", @zayed.id
    end
    assert response.body.index("data-branch-field") < response.body.index("package[name]"), "Branch comes first"
    assert_select "select[name='package[branch_id]']", 0

    get new_admin_provider_package_path(@academy, branch: "nope")
    assert_select ".chip-radio input[name='package[branch_id]'][checked]", 0
  end

  test "branch mode: saving needs one of this provider's active branches" do
    branch_mode!
    hidden = @academy.branches.create!(name: "Closed", status: "hidden", governorate: "cairo", area: "maadi")
    theirs = create_provider("Other Coach").branches.sole
    [ nil, "", "nope", hidden.id, theirs.id ].each do |branch|
      assert_no_difference -> { ProviderPackage.count } do
        post admin_provider_packages_path(@academy), params: { package: form(branch_id: branch) }
      end
      assert_response :unprocessable_entity
      assert_includes response.body, "Choose one of the open branches."
      assert_includes response.body, "Padel x8"
    end

    post admin_provider_packages_path(@academy), params: { package: form(branch_id: @maadi.id) }
    assert_redirected_to admin_provider_tab_path(@academy, "packages")
    assert_equal @maadi.id, @academy.provider_packages.find_by!(name: "Padel x8").branch_id
  end

  test "the admin save takes lock L1 through PackageBranchLock" do
    branch_mode!
    calls = 0
    wrap_locked(->(original, provider, blk) { calls += 1; original.call(provider, &blk) }) do
      post admin_provider_packages_path(@academy), params: { package: form(branch_id: @maadi.id) }
      pkg = @academy.provider_packages.find_by!(name: "Padel x8")
      patch admin_provider_package_path(@academy, pkg), params: { package: form(name: "Moved", branch_id: @zayed.id) }
    end
    assert_equal 2, calls
    assert_equal [ "Moved", @zayed.id ], @academy.provider_packages.find_by!(name: "Moved").then { [ _1.name, _1.branch_id ] }
  end

  test "a package with sales keeps its branch: the field is fixed and a change is refused" do
    branch_mode!
    pkg = make_package(branch_id: @zayed.id)
    sell(pkg)
    get edit_admin_provider_package_path(@academy, pkg)
    assert_select "fieldset[data-branch-field]" do
      assert_select "input[type=radio][name='package[branch_id]'][disabled]", 2
      assert_select "input[type=radio][value=?][checked]", @zayed.id
      assert_select "small", /sold/i
    end
    assert_select "input[type=hidden][name='package[branch_id]'][value=?]", @zayed.id

    patch admin_provider_package_path(@academy, pkg), params: { package: form(branch_id: @maadi.id) }
    assert_response :unprocessable_entity
    assert_includes response.body, "This package has sales, so its branch can&#39;t change."
    assert_equal [ "Basic", @zayed.id ], pkg.reload.then { [ _1.name, _1.branch_id ] }

    patch admin_provider_package_path(@academy, pkg), params: { package: form(name: "Renamed", branch_id: @zayed.id) }
    assert_redirected_to admin_provider_tab_path(@academy, "packages")
    assert_equal [ "Renamed", @zayed.id ], pkg.reload.then { [ _1.name, _1.branch_id ] }
  end

  test "an unsold package can move; its own hidden branch is kept" do
    branch_mode!
    pkg = make_package(branch_id: @zayed.id)
    get edit_admin_provider_package_path(@academy, pkg)
    assert_select "input[type=radio][name='package[branch_id]'][disabled]", 0
    @zayed.update_columns(status: "hidden")
    get edit_admin_provider_package_path(@academy, pkg)
    assert_select "input[type=radio][name='package[branch_id]'][value=?][checked]", @zayed.id
    patch admin_provider_package_path(@academy, pkg), params: { package: form(name: "Still here", branch_id: @zayed.id) }
    assert_redirected_to admin_provider_tab_path(@academy, "packages")
    patch admin_provider_package_path(@academy, pkg), params: { package: form(branch_id: @maadi.id) }
    assert_equal @maadi.id, pkg.reload.branch_id
  end

  test "academy mode: no branch anywhere and a sent branch is refused" do
    pkg = make_package
    get admin_provider_tab_path(@academy, "packages")
    assert_select ".lf-chips", 0
    assert_select "dt", text: "Branch", count: 0
    get new_admin_provider_package_path(@academy, branch: @maadi.id)
    assert_select "[data-branch-field]", 0
    assert_not_includes response.body, "package[branch_id]"
    get edit_admin_provider_package_path(@academy, pkg)
    assert_select "[data-branch-field]", 0

    post admin_provider_packages_path(@academy), params: { package: form }
    assert_redirected_to admin_provider_tab_path(@academy, "packages")
    assert_nil @academy.provider_packages.find_by!(name: "Padel x8").branch_id
    assert_no_difference -> { ProviderPackage.count } do
      post admin_provider_packages_path(@academy), params: { package: form(name: "With branch", branch_id: @maadi.id) }
    end
    assert_response :unprocessable_entity
  end

  # Review fix 2 (2026-12-24): the fit lines and the "fits nowhere" banner check a branch's own package at its branch only, as
  # the review card does (ReviewStatus -> PackageFit with the branch).
  test "branch mode: a package of one branch is checked at that branch only" do
    branch_mode!
    [ 0, 2, 4 ].each do |day|
      AvailabilityRule.create!(provider: @academy, branch: @maadi, kind: "group", weekday: day, start_time: "10:00",
                               end_time: "11:00", capacity: 5, published: true, sport_id: sport_id("padel"))
    end
    AvailabilityRule.create!(provider: @academy, branch: @zayed, kind: "group", weekday: 0, start_time: "10:00",
                             end_time: "11:00", capacity: 5, published: true, sport_id: sport_id("padel"))
    make_package(name: "Zayed x12", session_count: 12, branch_id: @zayed.id)
    get admin_provider_tab_path(@academy, "packages")
    assert_response :success
    assert_not_includes response.body, "Fits at Maadi"
    assert_includes response.body, "Zayed: only 5 fit"
    warning = response.body[/data-package-fit-warning>(.*?)<\/div>/m, 1]
    assert warning, "the fits-nowhere banner is missing"
    assert_includes warning, "Zayed x12"
  end
end

# Lock L1 for the admin's package save (M4-Q2), on real connections like M1's packages_by_races_test: the admin saving a
# package and the setting changing at the same moment. One waits; never a package of the other mode's shape.
class Admin::ProviderPackagesBranchRacesTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  setup do
    @admin = AdminUser.create!(email: "pkgrace@coachna.app", name: "Race", password: "Secret123")
    @provider = give_sports(Provider.create!(name: "Race Acad", kind: "academy", status: "approved"), "padel")
    @maadi = Branch.create!(provider: @provider, name: "Maadi", status: "active")
    @zayed = Branch.create!(provider: @provider, name: "Zayed", status: "active")
    @owner = give_sports(GymUser.create!(provider: @provider, name: "O", phone: "+201099771166", password_hash: "h", is_owner: true, status: "active"), "padel")
    post "/admin/login", params: { email: "pkgrace@coachna.app", password: "Secret123" }
  end

  teardown do
    ProviderPackage.where(provider_id: @provider.id).delete_all
    CoachSport.where(gym_user_id: @owner.id).delete_all
    GymUser.where(provider_id: @provider.id).delete_all
    Branch.where(provider_id: @provider.id).delete_all
    ProviderSport.where(provider_id: @provider.id).delete_all
    Provider.where(id: @provider.id).delete_all
    AdminUser.where(id: @admin.id).delete_all
  end

  def elsewhere
    db = PG.connect(ActiveRecord::Base.connection_db_config.configuration_hash.then { { host: _1[:host], port: _1[:port], dbname: _1[:database], user: _1[:username], password: _1[:password] }.compact })
    yield db
  ensure
    db&.close
  end

  def while_held(db, &work)
    done = Queue.new
    thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection { done << work.call }
    rescue StandardError => e
      done << e
    end
    sleep 0.4
    waited = done.empty?
    db.exec("COMMIT")
    thread.join(10)
    [ done.pop, waited ]
  end

  def packages_by = Provider.uncached { Provider.find(@provider.id).packages_by }

  test "the setting changing first: the admin's academy-mode save waits, then is refused for a missing branch" do
    elsewhere do |db|
      db.exec("BEGIN")
      db.exec_params("UPDATE providers SET packages_by = 'branch', updated_at = now() WHERE id = $1", [ @provider.id ])
      result, waited = while_held(db) do
        post admin_provider_packages_path(@provider), params: { package: { name: "8 sessions", session_count: "8", booking_type: "group",
                                                                           duration_days: "30", price_egp: "1200", sport: "padel" } }
        [ response.status, response.body[/Couldn.t save:<\/strong>[^<]*/] ]
      end
      assert_equal [ 422, "Couldn't save:</strong> Choose one of the open branches." ], result
      assert waited, "the admin's package save must wait for the setting change"
    end
    assert_equal 0, ProviderPackage.where(provider_id: @provider.id).count
  end

  test "an admin package save first: the setting change waits, then is refused" do
    @provider.update_columns(packages_by: "branch")
    elsewhere do |db|
      db.exec("BEGIN")
      db.exec_params("SELECT packages_by FROM providers WHERE id = $1 FOR SHARE", [ @provider.id ])
      db.exec_params(<<~SQL, [ @provider.id, sport_id("padel"), @maadi.id ])
        INSERT INTO provider_packages (provider_id, name, duration_days, price_piastres, session_count, booking_type, sport_id, branch_id, created_at, updated_at)
        VALUES ($1, '8 sessions', 30, 120000, 8, 'group', $2, $3, now(), now())
      SQL
      result, waited = while_held(db) do
        patch admin_provider_packages_by_path(@provider), params: { packages_by: "academy" }
        flash[:alert]
      end
      assert waited, "the setting change must wait for the package save"
      assert_equal "Remove the packages first.", result
    end
    assert_equal "branch", packages_by
    assert_equal [ @maadi.id ], ProviderPackage.where(provider_id: @provider.id).pluck(:branch_id)
  end

  test "the admin's save holds the provider: the setting change waits for it" do
    @provider.update_columns(packages_by: "branch")
    entered = Queue.new
    release = Queue.new
    saver = nil
    around = ->(original, provider, blk) { original.call(provider) { |mode| entered << mode; release.pop(timeout: 5); blk.call(mode) } }
    original = ProviderApp::PackageBranchLock.method(:locked)
    ProviderApp::PackageBranchLock.define_singleton_method(:locked) { |provider, &blk| around.call(original, provider, blk) }
    begin
      saver = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          session = open_session
          session.post "/admin/login", params: { email: "pkgrace@coachna.app", password: "Secret123" }
          session.post admin_provider_packages_path(@provider), params: { package: { name: "8 sessions", session_count: "8", booking_type: "group",
                                                                                     duration_days: "30", price_egp: "1200", sport: "padel", branch_id: @maadi.id } }
          session.response.status
        end
      end
      assert_equal "branch", entered.pop(timeout: 5), "the admin save must take PackageBranchLock.locked"
      elsewhere do |db|
        switch = Thread.new do
          # What PackagesByWriter does: the row FOR NO KEY UPDATE, then the switch only with no package on sale.
          db.exec("BEGIN")
          db.exec_params("SELECT id FROM providers WHERE id = $1 FOR NO KEY UPDATE", [ @provider.id ])
          changed = db.exec_params(<<~SQL, [ @provider.id ]).cmd_tuples
            UPDATE providers p SET packages_by = 'academy' WHERE p.id = $1
              AND NOT EXISTS (SELECT 1 FROM provider_packages pp WHERE pp.provider_id = p.id AND pp.archived_at IS NULL)
          SQL
          db.exec("COMMIT")
          changed
        end
        sleep 0.4
        assert switch.alive?, "the setting change must wait for the admin's save"
        release << :go
        assert_equal 302, saver.join(10)&.value
        assert_equal 0, switch.value, "the switch sees the new package and changes nothing"
      end
    ensure
      ProviderApp::PackageBranchLock.define_singleton_method(:locked, original)
    end
    assert_equal "branch", packages_by
    assert_equal [ @maadi.id ], ProviderPackage.where(provider_id: @provider.id).pluck(:branch_id)
  end
end
