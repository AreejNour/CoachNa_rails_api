require "test_helper"

# The sport on the admin's weekly slot, session and package forms.
class Admin::ProviderSportTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
    @provider = give_sports(Provider.create!(name: "Sports Academy", kind: "academy", status: "approved"), :swimming, :yoga)
    @branch = Branch.create!(provider: @provider, name: "Zayed", status: "active")
    @seq = 0
    @owner = member("Owner", [], is_owner: true, coaches: false)
    @sara = member("Sara", %w[swimming yoga])
  end

  def member(name, sports, **o)
    @seq += 1
    m = give_sports(GymUser.create!(provider: @provider, name: name, phone: format("+2010668%05d", @seq), password_hash: HASH,
                        status: "active", coaches: true, **o), *sports)
    m.coach_branches.create!(branch_id: @branch.id)
    m
  end

  def slot(**o)
    { rule: { branch_id: @branch.id, coach_id: @sara.id, weekday: "1", start_time: "18:00", end_time: "19:00", kind: "group",
              capacity: "8", audience: "mixed", published: "1" }.merge(o) }
  end

  test "a weekly slot asks for the sport and shows it in the list" do
    get new_admin_provider_rule_path(@provider)
    assert_select "select[name='rule[sport]'] option", 3
    post admin_provider_rules_path(@provider), params: slot
    assert_response :unprocessable_entity
    assert_includes response.body, "This coach teaches several sports. Choose the sport of this slot."
    post admin_provider_rules_path(@provider), params: slot(sport: "yoga")
    assert_equal [ "yoga" ], @provider.availability_rules.includes(:sport).map(&:sport_key)
    get admin_provider_schedule_path(@provider)
    assert_includes response.body, "Yoga"
    get edit_admin_provider_rule_path(@provider, @provider.availability_rules.first)
    assert_select "select[name='rule[sport]'] option[selected][value=yoga]"
  end

  test "a session on one date asks too" do
    form = { branch_id: @branch.id, coach_id: @sara.id, kind: "group", date: 3.days.from_now.strftime("%Y-%m-%d"), start: "18:00", end: "19:00", capacity: "5", audience: "mixed" }
    get admin_provider_new_session_path(@provider)
    assert_select "select[name='session[sport]']"
    post admin_provider_sessions_path(@provider), params: { session: form }
    assert_includes response.body, "Sara teaches several sports. Choose the sport of this session."
    post admin_provider_sessions_path(@provider), params: { session: form.merge(sport: "swimming") }
    assert_equal [ "swimming" ], @provider.session_slots.includes(:sport).map(&:sport_key)
    get admin_provider_session_path(@provider, @provider.session_slots.first)
    assert_includes response.body, "Swimming"
  end

  test "a package asks for its sport, and one without is marked" do
    form = { name: "Four", session_count: "4", booking_type: "group", duration_days: "30", price_egp: "500" }
    post admin_provider_packages_path(@provider), params: { package: form }
    assert_includes response.body, "Choose the sport of this package"
    post admin_provider_packages_path(@provider), params: { package: form.merge(sport: "yoga") }
    pkg = @provider.provider_packages.first
    assert_equal "yoga", pkg.sport_key
    patch admin_provider_package_path(@provider, pkg), params: { package: form.merge(sport: "swimming") }
    assert_equal "swimming", pkg.reload.sport_key
    pkg.update!(sport_id: nil)
    get admin_provider_path(@provider)
    assert_includes response.body, "Not chosen"
  end

  test "nothing is asked when there is one sport" do
    [ @provider, @sara ].each { give_sports(_1, "swimming") }
    [ new_admin_provider_rule_path(@provider), admin_provider_new_session_path(@provider), new_admin_provider_package_path(@provider) ].each do |path|
      get path
      assert_select "select[name$='[sport]']", 0
    end
  end

  test "removing a sport clients booked says why not" do
    post admin_provider_rules_path(@provider), params: slot(sport: "yoga")
    @provider.session_slots.order(:starts_at).first.update!(booked_count: 1)
    patch admin_provider_coach_path(@provider, @sara), params: { coach: { name: "Sara", sports_given: "1", sports: %w[swimming] } }
    assert_response :unprocessable_entity
    assert_includes response.body, "1 booked upcoming session"
  end
end
