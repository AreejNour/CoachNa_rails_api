require "test_helper"

# Out-of-range and malformed admin form input answers 422 with a message naming the problem, never 500.
class Admin::FormValidationTest < ActionDispatch::IntegrationTest
  @@seq = 0

  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    @provider = create_provider("Hana Coach")
    @branch = @provider.branches.sole
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  def create_provider(name, kind: "trainer")
    @@seq += 1
    Admin::ProviderCreation.call(admin: @admin, params: {
      kind: kind, name: name, owner_name: name, phone: format("10%08d", @@seq + 500), country: "EG", sports: [ "padel" ],
      branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }, commission: "15", owner_sports: [ "yoga" ]
    })
  end

  def promo(attrs = {})
    { promo_code: { code: "SUMMER50", kind: "percent", value: "50", active: "1" }.merge(attrs) }
  end

  test "promo numbers out of range or not finite are refused with a message" do
    [ { max_discount_egp: "50000000" }, { min_price_egp: "NaN" }, { max_discount_egp: "Infinity" },
      { max_uses: "3000000000" }, { max_uses_per_client: "99999999999" }, { value: "99999999999" } ].each do |bad|
      assert_no_difference -> { PromoCode.count }, bad.inspect do
        post admin_promo_codes_path, params: promo(bad)
      end
      assert_response :unprocessable_entity, bad.inspect
    end
  end

  test "promo with an impossible date is a form error" do
    post admin_promo_codes_path, params: promo(starts_at: "2026-13-45T00:00")
    assert_response :unprocessable_entity
    assert_includes response.body, "not a valid date"
  end

  test "promo money accepts Arabic digits" do
    post admin_promo_codes_path, params: promo(max_discount_egp: "١٥٠٫٥")
    assert_equal 15_050, PromoCode.find_by!(code: "SUMMER50").max_discount_piastres
  end

  test "weekly slot capacity above the maximum is refused and the message names it" do
    post admin_provider_rules_path(@provider), params: { rule: { branch_id: @branch.id, weekday: "0", start_time: "18:00",
      end_time: "19:00", kind: "group", capacity: "99999999999", audience: "mixed", published: "1" } }
    assert_response :unprocessable_entity
    assert_includes response.body, "Group capacity must be a whole number from 1 to 1000"
  end

  test "provider package price and sessions above the maximum are refused" do
    { price_egp: "30000000", session_count: "2000000000" }.each do |field, value|
      attrs = { name: "Pack", session_count: "8", booking_type: "group", duration_days: "30", price_egp: "500" }.merge(field => value)
      assert_no_difference -> { @provider.provider_packages.count } do
        post admin_provider_packages_path(@provider), params: { package: attrs }
      end
      assert_response :unprocessable_entity
    end
    assert_includes response.body, "Sessions must be a whole number from 1 to 1000"
  end

  test "branch form names the wrong field" do
    post admin_provider_branches_path(@provider), params: { branch: { name: "x" * 101, governorate: "cairo", area: "maadi", session_minutes: "45" } }
    assert_includes response.body, "The branch name must be 1-100 characters."
  end

  test "two active branches can't share a name" do
    attrs = { name: " hana COACH ", governorate: "cairo", area: "maadi", session_minutes: "45" }
    name = @branch.name
    post admin_provider_branches_path(@provider), params: { branch: attrs.merge(name: " #{name.upcase} ") }
    assert_response :unprocessable_entity
    assert_includes response.body, "Another active branch already has this name."
    post admin_provider_branches_path(@provider), params: { branch: attrs.merge(name: "Other") }
    assert_redirected_to admin_provider_tab_path(@provider, "branches")
  end

  test "commission needs 0 to 100 with at most two decimals" do
    @provider.update!(status: "pending_review")
    [ "12.345", "0x10", "1e1", "101" ].each do |bad|
      post admin_approve_provider_path(@provider), params: { commission: bad }
      assert_match(/\ACommission must be/, flash[:alert].to_s, bad)
    end
  end

  test "a long decision reason is refused" do
    @provider.update!(status: "approved")
    post admin_suspend_provider_path(@provider), params: { reason: "x" * 501 }
    assert_match(/500 characters/, flash[:alert].to_s)
    assert_equal "approved", @provider.reload.status
  end

  test "admin sign-in keeps the email and survives null bytes" do
    delete "/admin/logout"
    post "/admin/login", params: { email: "team@coachna.app", password: "wrong" }
    assert_includes response.body, 'value="team@coachna.app"'
    post "/admin/login", params: { email: "team\u0000@coachna.app", password: "pass\u0000word" }
    assert_response :ok
  end

  test "admin passwords need 8 characters" do
    admin = AdminUser.new(email: "b@coachna.app", name: "B", password: "short")
    assert_not admin.valid?
  end
end
