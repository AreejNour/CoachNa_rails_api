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
      governorate: "giza", area: "sheikh_zayed", commission: "15"
    })
  end

  def valid(overrides = {})
    { name: "Padel x8", session_count: "8", booking_type: "private", party_size: "2",
      duration_days: "30", price_egp: "1200.50" }.merge(overrides)
  end

  def make_package(provider = @provider, **attrs)
    provider.provider_packages.create!({ name: "Basic", session_count: 4, booking_type: "group", party_size: nil,
                                         duration_days: 30, price_piastres: 25_000 }.merge(attrs))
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
    assert_redirected_to admin_provider_path(@provider)
    assert_equal "Package added.", flash[:notice]
    pk = @provider.provider_packages.find_by!(name: "Padel x8")
    assert_equal [ 8, "private", 2, 30, 120_050 ], [ pk.session_count, pk.booking_type, pk.party_size, pk.duration_days, pk.price_piastres ]
  end

  test "create a group package ignores party size" do
    sign_in
    post admin_provider_packages_path(@provider), params: { package: valid(booking_type: "group", party_size: "2") }
    assert_redirected_to admin_provider_path(@provider)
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
      assert_includes response.body, "Check the values:"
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
    assert_redirected_to admin_provider_path(@provider)
    assert_equal "Package saved.", flash[:notice]
    assert_equal [ "Renamed", 30_050 ], [ pk.reload.name, pk.price_piastres ]
  end

  test "archive archives and hides edit" do
    sign_in
    pk = make_package
    post archive_admin_provider_package_path(@provider, pk)
    assert_redirected_to admin_provider_path(@provider)
    assert_equal "Package archived.", flash[:notice]
    assert_not_nil pk.reload.archived_at

    get edit_admin_provider_package_path(@provider, pk)
    assert_redirected_to admin_provider_path(@provider)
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
      assert_redirected_to admin_provider_path(@provider)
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
    get admin_provider_path(@provider)
    assert_includes response.body, "No packages yet — clients can't book until there is one."
    assert_includes response.body, "Add package"

    pk = make_package(name: "Private pack", booking_type: "private", party_size: 2, session_count: 8)
    old = make_package(name: "Old pack")
    old.update!(archived_at: Time.current)
    get admin_provider_path(@provider)
    assert_includes response.body, "8 sessions · private (party 2)"
    assert_includes response.body, "EGP 250"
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
end
