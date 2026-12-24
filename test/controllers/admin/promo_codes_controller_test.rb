require "test_helper"

class Admin::PromoCodesControllerTest < ActionDispatch::IntegrationTest
  @@seq = 0

  WARNING = "Tamareeno loses money on 1 package(s) with this code (worst case EGP 270.00)".freeze

  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team Lead", password: "Secret123")
    # One 20% coach with an EGP 900 package: a 50% code loses 45000 - 18000 = 27000 on it.
    @coach = Coach.create!(full_name: "Mona Coach", phone: uniq_phone, password_hash: "h",
                           status: "approved", commission_percent: 20)
    @pkg = CoachPackage.create!(coach: @coach, name: "Gold Plan", price_piastres: 90_000,
                                duration_days: 30, includes: {})
  end

  def sign_in
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  def uniq_phone
    @@seq += 1
    format("+20124%07d", @@seq)
  end

  def make_code(attrs = {})
    PromoCode.create!({ code: "SUMMER50", kind: "percent", value: 50, funded_by: "platform",
                        created_by_admin_id: @admin.id }.merge(attrs))
  end

  def form_params(attrs = {})
    { promo_code: { code: "summer50", kind: "percent", value: "50", active: "1" }.merge(attrs) }
  end

  # ---------------------------------------------------------------------------
  # Auth
  # ---------------------------------------------------------------------------

  test "every page requires sign-in" do
    code = make_code
    get admin_promo_codes_path
    assert_redirected_to "/admin/login"
    get new_admin_promo_code_path
    assert_redirected_to "/admin/login"
    get admin_promo_code_path(code)
    assert_redirected_to "/admin/login"
    get edit_admin_promo_code_path(code)
    assert_redirected_to "/admin/login"
    post admin_promo_codes_path, params: form_params(code: "OTHER")
    assert_redirected_to "/admin/login"
    patch admin_promo_code_path(code), params: form_params(value: "10")
    assert_redirected_to "/admin/login"
    post deactivate_admin_promo_code_path(code)
    assert_redirected_to "/admin/login"
    assert_equal 1, PromoCode.count
    assert code.reload.active
  end

  # ---------------------------------------------------------------------------
  # List
  # ---------------------------------------------------------------------------

  test "index lists codes with kind, value, uses and creator" do
    sign_in
    code = make_code(max_uses: 100)
    client = Client.create!(full_name: "Payer", phone: uniq_phone, password_hash: "h")
    sub = Subscription.create!(client: client, coach: @coach, package_id: @pkg.id, status: "active",
                               price_piastres: 90_000, commission_percent: 20, commission_piastres: -27_000,
                               discount_piastres: 45_000, promo_code_id: code.id,
                               starts_at: Time.current, ends_at: 30.days.from_now)
    Payment.create!(client_id: client.id, purpose: "subscription", subscription_id: sub.id,
                    amount_piastres: 45_000, provider: "simulated", status: "paid", paid_at: Time.current)

    get admin_promo_codes_path
    assert_response :ok
    assert_includes @response.body, "SUMMER50"
    assert_includes @response.body, "50%"
    assert_includes @response.body, "1 / 100"
    assert_includes @response.body, "Team Lead"
    assert_includes @response.body, "Promo codes"
  end

  test "index filters by active, inactive and expired" do
    sign_in
    make_code(code: "LIVECODE")
    make_code(code: "OFFCODE", active: false)
    make_code(code: "OLDCODE", starts_at: 10.days.ago, ends_at: 1.day.ago)

    get admin_promo_codes_path(filter: "expired")
    assert_includes @response.body, "OLDCODE"
    assert_not_includes @response.body, "LIVECODE"
    assert_not_includes @response.body, "OFFCODE"

    get admin_promo_codes_path(filter: "inactive")
    assert_includes @response.body, "OFFCODE"
    assert_not_includes @response.body, "LIVECODE"

    get admin_promo_codes_path(filter: "active")
    assert_includes @response.body, "LIVECODE"
    assert_not_includes @response.body, "OLDCODE"
  end

  test "the sidebar links to promo codes" do
    sign_in
    get admin_root_path
    assert_includes @response.body, admin_promo_codes_path
  end

  # ---------------------------------------------------------------------------
  # Create
  # ---------------------------------------------------------------------------

  test "new renders the form" do
    sign_in
    get new_admin_promo_code_path
    assert_response :ok
    assert_includes @response.body, "New promo code"
    assert_includes @response.body, "Gold Plan"
  end

  test "create saves an upcased, platform-funded code owned by the signed-in admin" do
    sign_in
    assert_difference -> { PromoCode.count }, 1 do
      post admin_promo_codes_path, params: form_params(funded_by: "coach")
    end
    code = PromoCode.last
    assert_redirected_to admin_promo_code_path(code)
    assert_equal "SUMMER50", code.code
    assert_equal "platform", code.funded_by
    assert_equal @admin.id, code.created_by_admin_id
    assert code.active
  end

  test "form dates are Cairo time" do
    sign_in
    post admin_promo_codes_path, params: form_params(starts_at: "2026-12-01T00:00", ends_at: "2026-12-31T23:59")
    code = PromoCode.find_by!(code: "SUMMER50")
    assert_equal Time.utc(2026, 11, 30, 22, 0), code.starts_at
    assert_equal Time.utc(2026, 12, 31, 21, 59), code.ends_at

    get edit_admin_promo_code_path(code)
    assert_includes @response.body, 'value="2026-12-01T00:00"'
    assert_includes @response.body, "(Cairo time)"
  end

  test "create converts EGP money fields to piastres" do
    sign_in
    post admin_promo_codes_path, params: form_params(code: "FLAT", kind: "fixed", value: "100",
                                                    min_price_egp: "500")
    code = PromoCode.find_by!(code: "FLAT")
    assert_equal 10_000, code.value
    assert_equal 50_000, code.min_price_piastres

    post admin_promo_codes_path, params: form_params(code: "CAPPED", value: "30", max_discount_egp: "200")
    assert_equal 20_000, PromoCode.find_by!(code: "CAPPED").max_discount_piastres
  end

  test "create saves restrictions and the allow-list" do
    sign_in
    a = Client.create!(full_name: "Allowed Ann", phone: uniq_phone, password_hash: "h")
    post admin_promo_codes_path, params: form_params(
      restrict_coach_id: @coach.id, restrict_package_id: @pkg.id, min_duration_days: "30",
      max_duration_days: "90", max_uses: "5", new_patients_only: "1", client_ids: [ a.id ],
    )
    code = PromoCode.find_by!(code: "SUMMER50")
    assert_equal @coach.id, code.restrict_coach_id
    assert_equal @pkg.id, code.restrict_package_id
    # Package length is no longer set from the admin form.
    assert_nil code.min_duration_days
    assert_nil code.max_duration_days
    assert_equal 5, code.max_uses
    assert code.new_patients_only
    assert_equal [ a.id ], code.promo_code_clients.pluck(:client_id)
  end

  test "create re-renders with errors when invalid" do
    sign_in
    assert_no_difference -> { PromoCode.count } do
      post admin_promo_codes_path, params: form_params(code: "x!", value: "150")
    end
    assert_response :unprocessable_entity
    assert_includes @response.body, "New promo code"
  end

  test "saving a code that can lose money shows the warning" do
    sign_in
    post admin_promo_codes_path, params: form_params
    follow_redirect!
    assert_includes @response.body, WARNING
  end

  test "no warning when the code cannot lose money" do
    sign_in
    post admin_promo_codes_path, params: form_params(value: "10")
    follow_redirect!
    assert_not_includes @response.body, "Tamareeno loses money"
  end

  test "preview shows the warning without saving" do
    sign_in
    assert_no_difference -> { PromoCode.count } do
      post admin_promo_codes_path, params: form_params.merge(preview: "1")
    end
    assert_response :ok
    assert_includes @response.body, WARNING
  end

  test "searching clients in the form lists matches by name or phone without saving" do
    sign_in
    Client.create!(full_name: "Layla Hassan", phone: "+201119998877", password_hash: "h")
    Client.create!(full_name: "Omar Said", phone: uniq_phone, password_hash: "h")

    assert_no_difference -> { PromoCode.count } do
      post admin_promo_codes_path, params: form_params(client_q: "Layla").merge(search_clients: "1")
    end
    assert_response :ok
    assert_includes @response.body, "Layla Hassan"
    assert_not_includes @response.body, "Omar Said"

    post admin_promo_codes_path, params: form_params(client_q: "9998877").merge(search_clients: "1")
    assert_includes @response.body, "Layla Hassan"
  end

  # ---------------------------------------------------------------------------
  # Show / edit / update / deactivate
  # ---------------------------------------------------------------------------

  test "show renders the code" do
    sign_in
    code = make_code(value: 10)
    get admin_promo_code_path(code)
    assert_response :ok
    assert_includes @response.body, "SUMMER50"
    assert_includes @response.body, "Team Lead"
  end

  test "edit and update change the rules but never the code text" do
    sign_in
    code = make_code(value: 10)
    get edit_admin_promo_code_path(code)
    assert_response :ok
    assert_includes @response.body, "SUMMER50"
    assert_not_includes @response.body, 'name="promo_code[code]"'

    patch admin_promo_code_path(code), params: form_params(value: "15", code: "RENAMED")
    assert_redirected_to admin_promo_code_path(code)
    code.reload
    assert_equal 15, code.value
    assert_equal "SUMMER50", code.code
    assert_equal @admin.id, code.created_by_admin_id
  end

  test "update replaces the allow-list" do
    sign_in
    code = make_code(value: 10)
    a = Client.create!(full_name: "Ann", phone: uniq_phone, password_hash: "h")
    b = Client.create!(full_name: "Bob", phone: uniq_phone, password_hash: "h")
    code.promo_code_clients.create!(client_id: a.id)

    patch admin_promo_code_path(code), params: form_params(value: "10", client_ids: [ b.id ])
    assert_equal [ b.id ], code.reload.promo_code_clients.pluck(:client_id)
  end

  test "preview on edit does not save" do
    sign_in
    code = make_code(value: 10)
    a = Client.create!(full_name: "Ann", phone: uniq_phone, password_hash: "h")

    patch admin_promo_code_path(code), params: form_params(value: "50", client_ids: [ a.id ]).merge(preview: "1")
    assert_response :ok
    assert_includes @response.body, WARNING
    assert_equal 10, code.reload.value
    assert_empty code.promo_code_clients
  end

  test "update with errors re-renders the form" do
    sign_in
    code = make_code(value: 10)
    patch admin_promo_code_path(code), params: form_params(value: "120")
    assert_response :unprocessable_entity
    assert_equal 10, code.reload.value
  end

  test "deactivate switches the code off and keeps it" do
    sign_in
    code = make_code
    post deactivate_admin_promo_code_path(code)
    assert_redirected_to admin_promo_code_path(code)
    assert_not code.reload.active
    assert PromoCode.exists?(code.id)
  end

  test "deactivate works even when the code no longer passes today's rules" do
    sign_in
    code = make_code(kind: "fixed", value: 80_000)
    @pkg.update!(price_piastres: 50_000) # 80000 is now above the 49000 maximum
    post deactivate_admin_promo_code_path(code)
    assert_not code.reload.active
  end

  test "editing keeps a restriction to an inactive package and a non-approved coach" do
    sign_in
    @coach.update!(status: "suspended")
    @pkg.update!(is_active: false)
    code = make_code(value: 10, restrict_coach_id: @coach.id, restrict_package_id: @pkg.id)

    get edit_admin_promo_code_path(code)
    assert_response :ok
    assert_match(/<option value="#{@coach.id}" selected>Mona Coach \(suspended\)/, @response.body)
    assert_match(/<option value="#{@pkg.id}" data-coach-id="#{@coach.id}" selected>.*Gold Plan.*\(inactive\)/m, @response.body)

    # The browser posts back what the form selected.
    patch admin_promo_code_path(code), params: form_params(value: "15", restrict_coach_id: @coach.id,
                                                          restrict_package_id: @pkg.id)
    assert_redirected_to admin_promo_code_path(code)
    code.reload
    assert_equal 15, code.value
    assert_equal @coach.id, code.restrict_coach_id
    assert_equal @pkg.id, code.restrict_package_id
  end

  test "an unknown coach or package id is a form error, not a crash" do
    sign_in
    assert_no_difference -> { PromoCode.count } do
      post admin_promo_codes_path, params: form_params(restrict_coach_id: SecureRandom.uuid)
    end
    assert_response :unprocessable_entity

    assert_no_difference -> { PromoCode.count } do
      post admin_promo_codes_path, params: form_params(restrict_package_id: SecureRandom.uuid)
    end
    assert_response :unprocessable_entity
  end

  test "unknown client ids in the allow-list are dropped" do
    sign_in
    a = Client.create!(full_name: "Real Ann", phone: uniq_phone, password_hash: "h")
    post admin_promo_codes_path, params: form_params(client_ids: [ a.id, SecureRandom.uuid ])
    code = PromoCode.find_by!(code: "SUMMER50")
    assert_redirected_to admin_promo_code_path(code)
    assert_equal [ a.id ], code.promo_code_clients.pluck(:client_id)
  end

  test "create saves uses per patient, or none when blank" do
    sign_in
    post admin_promo_codes_path, params: form_params(code: "THREE", max_uses_per_client: "3")
    assert_equal 3, PromoCode.find_by!(code: "THREE").max_uses_per_client
    post admin_promo_codes_path, params: form_params(code: "NOLIMIT", max_uses_per_client: "")
    assert_nil PromoCode.find_by!(code: "NOLIMIT").max_uses_per_client
  end

  test "a save that leaves out uses per patient keeps the limit (1 on create)" do
    sign_in
    post admin_promo_codes_path, params: form_params(code: "NOFIELD")
    assert_equal 1, PromoCode.find_by!(code: "NOFIELD").max_uses_per_client
    code = make_code(max_uses_per_client: 2)
    patch admin_promo_code_path(code), params: form_params(value: "40")
    assert_equal 40, code.reload.value
    assert_equal 2, code.max_uses_per_client
    patch admin_promo_code_path(code), params: form_params(value: "40", max_uses_per_client: "")
    assert_nil code.reload.max_uses_per_client
  end

  test "the form has no package length fields and styled date pickers" do
    sign_in
    get new_admin_promo_code_path
    assert_select "input[name='promo_code[min_duration_days]']", 0
    assert_select "input[name='promo_code[max_duration_days]']", 0
    assert_select "input[type=datetime-local][name='promo_code[starts_at]']"
    assert_select "input[type=datetime-local][name='promo_code[ends_at]']"
    assert_match(/input\[type=datetime-local\]/, response.body)
  end

  test "new and edit show the uses per patient value" do
    sign_in
    get new_admin_promo_code_path
    assert_select "input[name='promo_code[max_uses_per_client]'][value='1']"
    code = make_code
    get edit_admin_promo_code_path(code)
    assert_select "input[name='promo_code[max_uses_per_client]'][value='1']"
    code.update!(max_uses_per_client: nil)
    get edit_admin_promo_code_path(code)
    assert_select "input[name='promo_code[max_uses_per_client]'][value='']"
  end

  test "package options carry their coach id for the coach filter" do
    sign_in
    get new_admin_promo_code_path
    assert_select "select#promo_code_restrict_package_id option[value='#{@pkg.id}'][data-coach-id='#{@coach.id}']"
  end

  test "index and show display the per-patient limit" do
    sign_in
    one = make_code
    none = make_code(code: "FREEFORALL", max_uses_per_client: nil)
    get admin_promo_codes_path
    assert_select "th", text: "Per client"
    assert_select "tr", text: /SUMMER50.*\b1\b/m
    assert_select "tr", text: /FREEFORALL.*∞/m
    get admin_promo_code_path(none)
    assert_select "dl.kv", text: /Uses per client\s*∞/
    get admin_promo_code_path(one)
    assert_select "dl.kv", text: /Uses per client\s*1/
  end

  test "there is no delete" do
    sign_in
    code = make_code
    delete admin_promo_code_path(code)
    assert PromoCode.exists?(code.id)
  end

  test "the admin chooses where a code works, and sees it on the list and the code's page" do
    sign_in
    get new_admin_promo_code_path
    assert_select "select[name='promo_code[applies_to]'] option" do |options|
      assert_equal [ "Nutrition plans", "Training (academies and private coaches)", "Both" ], options.map(&:text)
    end

    post admin_promo_codes_path, params: form_params(code: "TRAIN10", value: "10", applies_to: "training")
    code = PromoCode.find_by!(code: "TRAIN10")
    assert_equal "training", code.applies_to

    get admin_promo_code_path(code)
    assert_includes response.body, "Training (academies and private coaches)"
    get admin_promo_codes_path
    assert_select "th", text: "Works on"
  end

  test "a save that doesn't send where it works keeps it" do
    code = make_code(applies_to: "training")
    sign_in
    patch admin_promo_code_path(code), params: form_params(value: "10")
    assert_equal "training", code.reload.applies_to
  end
  # ---------------------------------------------------------------------------
  # Look (design boards APromos, APromo, APromoForm)
  # ---------------------------------------------------------------------------

  test "the list opens with three counts and shows each code with an icon and an open arrow" do
    sign_in
    make_code(code: "LIVECODE")
    make_code(code: "OFFCODE", active: false)
    make_code(code: "OLDCODE", starts_at: 10.days.ago, ends_at: 1.day.ago)
    get admin_promo_codes_path
    assert_select ".record-stats .record-stat", 3
    assert_select ".record-stat", text: /1\s*Active codes/
    assert_select ".record-stat", text: /0\s*Paid uses, all codes/
    assert_select ".record-stat", text: /2\s*Inactive or expired/
    assert_select "a[href=?]", new_admin_promo_code_path do
      assert_select "svg use[href='#i-plus']"
    end
    assert_select "table.prov-list tbody tr", 3
    assert_select "table.prov-list .who-cell .promo-ico svg use[href='#i-tag']", 3
    assert_select "a[aria-label='Open LIVECODE'][href=?]", admin_promo_code_path(PromoCode.find_by!(code: "LIVECODE"))
  end

  test "the code's page shows counts, a rules list and the client list" do
    sign_in
    code = make_code(max_uses: 100)
    client = Client.create!(full_name: "Layla Hassan", phone: uniq_phone, password_hash: "h")
    code.replace_clients!([ client.id ])
    get admin_promo_code_path(code)
    assert_select ".record-stats .record-stat", 3
    assert_select ".record-stat", text: /Paid uses\s*0\s*of 100/
    assert_select ".record-stat", text: /Per client\s*1\s*use each/
    assert_select ".record-stat", text: /Runs\s*Any time/
    assert_select "dl.kv dt", text: /Discount/
    assert_select "a.btn[href=?]", edit_admin_promo_code_path(code) do
      assert_select "svg use[href='#i-pen']"
    end
    assert_select ".promo-clients a.ov-row[href=?]", admin_client_path(client), text: /Layla Hassan/
    assert_select ".promo-clients .card-head .pill", "1"
  end

  test "the form is split into sections with kind chips, an active switch and a save bar" do
    sign_in
    get new_admin_promo_code_path
    titles = css_select(".form-sec-label h2").map { _1.text.strip }
    assert_equal [ "Code", "Discount", "When and how often", "Who and what it applies to" ], titles
    assert_select "select[name='promo_code[kind]']", 0
    assert_select ".chip-radio input[type=radio][name='promo_code[kind]']", 2
    assert_select ".chip-radio input[type=radio][name='promo_code[kind]'][value=percent][checked]"
    assert_select ".switch-row input[type=checkbox][role=switch][name='promo_code[active]']"
    assert_select ".save-bar button[type=submit]", text: /Save/
    assert_select ".save-bar a[href=?]", admin_promo_codes_path, text: "Cancel"
    assert_select "button[name=preview][value='1']", text: /Check for losses/
  end
end
