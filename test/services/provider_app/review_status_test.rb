require "test_helper"

class ProviderApp::ReviewStatusTest < ActiveSupport::TestCase
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "incomplete")
    @branch   = Branch.create!(provider: @provider, name: "Test Trainer Branch", status: "active")
  end

  test "bare trainer is missing sports, package, documents and area (not gender_policy)" do
    assert_equal %w[sports package documents area schedule], ProviderApp::ReviewStatus.missing(@provider)
  end

  test "trainer with gender_policy + sport + 1 active package + all 3 docs has nothing missing" do
    @branch.update!(gender_policy: "mixed", governorate: "cairo", area: "maadi")
    @provider.update!(sports: %w[football])
    ProviderPackage.create!(
      provider: @provider, name: "Basic", duration_days: 30, price_piastres: 10_000,
      session_count: 8, booking_type: "private", party_size: 1
    )
    %w[id_front id_back certification].each do |kind|
      Document.create!(provider: @provider, kind: kind, file_path: "x")
    end

    add_published_rule(@provider, @branch)

    assert_equal [], ProviderApp::ReviewStatus.missing(@provider)
  end

  test "trainer with gender_policy but no package still missing package and documents" do
    @branch.update!(gender_policy: "women")

    assert_equal %w[sports package documents area schedule], ProviderApp::ReviewStatus.missing(@provider)
  end

  test "trainer with gender_policy + package but only 2 docs still missing documents" do
    @branch.update!(gender_policy: "mixed", governorate: "cairo", area: "maadi")
    @provider.update!(sports: %w[tennis])
    ProviderPackage.create!(
      provider: @provider, name: "Basic", duration_days: 30, price_piastres: 10_000,
      session_count: 8, booking_type: "private", party_size: 1
    )
    Document.create!(provider: @provider, kind: "id_front", file_path: "x")
    Document.create!(provider: @provider, kind: "id_back", file_path: "x")

    add_published_rule(@provider, @branch)

    assert_equal %w[documents], ProviderApp::ReviewStatus.missing(@provider)
  end

  test "gender_policy is a gap only for gyms" do
    assert_not_includes ProviderApp::ReviewStatus.missing(@provider), "gender_policy"
    @provider.update!(kind: "gym")
    assert_includes ProviderApp::ReviewStatus.missing(@provider), "gender_policy"
  end

  test "gym kind does not require documents but requires working_hours if blank" do
    @provider.update!(kind: "gym")
    @branch.update!(gender_policy: "mixed")
    ProviderPackage.create!(
      provider: @provider, name: "Basic", duration_days: 30, price_piastres: 10_000,
      session_count: 8, booking_type: "private", party_size: 1
    )

    # working_hours blank => gap
    assert_includes ProviderApp::ReviewStatus.missing(@provider), "working_hours"
    assert_not_includes ProviderApp::ReviewStatus.missing(@provider), "documents"
    assert_not_includes ProviderApp::ReviewStatus.missing(@provider), "area"
  end
  def add_published_rule(provider, branch)
    # Three weekdays, so the 8-session packages above fit (5 per weekday alone is too few).
    [ 0, 2, 4 ].each do |weekday|
      AvailabilityRule.create!(provider: provider, branch: branch, kind: "private", weekday: weekday,
                               start_time: "09:00", end_time: "10:00", published: true)
    end
  end

  def complete_academy(docs:)
    academy = Provider.create!(name: "Swim Academy", kind: "academy", status: "incomplete", sports: [])
    GymUser.create!(provider: academy, name: "Owner", phone: "+201055500#{rand(100..999)}", is_owner: true, status: "active",
                    coaches: true, sports: %w[swimming])
    Branch.create!(provider: academy, name: "Main", status: "active", gender_policy: "mixed", governorate: "giza", area: "october")
    ProviderPackage.create!(provider: academy, name: "Group", duration_days: 30, price_piastres: 10_000,
                            session_count: 8, booking_type: "group", party_size: nil)
    docs.each { |kind| Document.create!(provider: academy, kind: kind, file_path: "x") }
    add_published_rule(academy, academy.branch)
    academy
  end

  test "an academy needs a commercial registration, not a certification" do
    academy = complete_academy(docs: %w[id_front id_back certification])
    assert_equal %w[documents], ProviderApp::ReviewStatus.missing(academy)
  end

  test "a complete academy has nothing missing" do
    academy = complete_academy(docs: %w[id_front id_back commercial_registration])
    assert_equal [], ProviderApp::ReviewStatus.missing(academy)
  end

  test "an academy needs a sport for every coaching member" do
    academy = complete_academy(docs: %w[id_front id_back commercial_registration])
    academy.gym_users.first.update!(sports: [])
    assert_equal %w[sports], ProviderApp::ReviewStatus.missing(academy)
  end

  test "a private coach with two sports has a sports gap" do
    @provider.update!(sports: %w[football tennis])
    assert_includes ProviderApp::ReviewStatus.missing(@provider), "sports"

    @provider.update!(sports: %w[tennis])
    assert_not_includes ProviderApp::ReviewStatus.missing(@provider), "sports"
  end

  test "a gym never has a sports gap" do
    gym = Provider.create!(name: "Gym", kind: "gym", status: "incomplete")
    Branch.create!(provider: gym, name: "Main", status: "active")
    assert_not_includes ProviderApp::ReviewStatus.missing(gym), "sports"
  end
  test "a per-coach academy needs every coaching member to have a sport" do
    academy = complete_academy(docs: %w[id_front id_back commercial_registration])
    academy.update!(sports: [])
    owner = GymUser.create!(provider: academy, name: "Owner", phone: "+201055550001", is_owner: true, status: "active")
    coach = GymUser.create!(provider: academy, name: "Sara", phone: "+201055550002", status: "invited", sports: %w[tennis])
    assert_equal %w[sports], ProviderApp::ReviewStatus.missing(academy)

    owner.update!(sports: %w[football])
    assert_equal [], ProviderApp::ReviewStatus.missing(academy)

    coach.update!(status: "removed", sports: [])
    assert_equal [], ProviderApp::ReviewStatus.missing(academy)
  end

  test "a per-coach academy with nobody coaching has a sports gap" do
    academy = complete_academy(docs: %w[id_front id_back commercial_registration])
    academy.gym_users.update_all(coaches: false)

    assert_equal %w[sports], ProviderApp::ReviewStatus.missing(academy)
  end

  test "schedule is a gap for a trainer until a published rule exists on an active branch" do
    assert_includes ProviderApp::ReviewStatus.missing(@provider), "schedule"

    rule = AvailabilityRule.create!(provider: @provider, branch: @branch, kind: "private", weekday: 1,
                                    start_time: "09:00", end_time: "10:00", published: false)
    assert_includes ProviderApp::ReviewStatus.missing(@provider), "schedule"

    rule.update!(published: true)
    assert_not_includes ProviderApp::ReviewStatus.missing(@provider), "schedule"
  end

  test "a published rule on a hidden branch does not count toward schedule" do
    hidden = Branch.create!(provider: @provider, name: "Hidden", status: "hidden")
    AvailabilityRule.create!(provider: @provider, branch: hidden, kind: "private", weekday: 1,
                             start_time: "09:00", end_time: "10:00", published: true)

    assert_includes ProviderApp::ReviewStatus.missing(@provider), "schedule"
  end

  test "schedule is never a gap for a gym" do
    @provider.update!(kind: "gym")
    assert_not_includes ProviderApp::ReviewStatus.missing(@provider), "schedule"
  end

  test "a package that fits no branch is a package_fit gap, a partial fit or no times is not" do
    ProviderPackage.create!(provider: @provider, name: "Basic", duration_days: 30, price_piastres: 10_000,
                            session_count: 12, booking_type: "private", party_size: 1)
    assert_not_includes ProviderApp::ReviewStatus.missing(@provider), "package_fit"

    AvailabilityRule.create!(provider: @provider, branch: @branch, kind: "private", weekday: 0, start_time: "10:00",
                             end_time: "11:00", published: true)
    assert_includes ProviderApp::ReviewStatus.missing(@provider), "package_fit"

    other = Branch.create!(provider: @provider, name: "Other", status: "active")
    [ 0, 2, 4 ].each do |d|
      AvailabilityRule.create!(provider: @provider, branch: other, kind: "private", weekday: d, start_time: "10:00",
                               end_time: "11:00", published: true)
    end
    assert_not_includes ProviderApp::ReviewStatus.missing(@provider), "package_fit"
  end

  test "a gym never has a package_fit gap" do
    gym = Provider.create!(name: "Gym", kind: "gym", status: "incomplete")
    Branch.create!(provider: gym, name: "Gym Branch", status: "active")
    ProviderPackage.create!(provider: gym, name: "Monthly", duration_days: 30, price_piastres: 10_000)
    assert_not_includes ProviderApp::ReviewStatus.missing(gym), "package_fit"
  end
end
