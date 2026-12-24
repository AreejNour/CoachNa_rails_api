require "test_helper"

class ProviderApp::ReviewStatusTest < ActiveSupport::TestCase
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "incomplete")
    @branch   = Branch.create!(provider: @provider, name: "Test Trainer Branch", status: "active")
  end

  test "bare trainer is missing sports, package, documents and area (not gender_policy)" do
    assert_equal %w[sports package documents area], ProviderApp::ReviewStatus.missing(@provider)
  end

  test "trainer with gender_policy + sport + 1 active package + all 3 docs has nothing missing" do
    @branch.update!(gender_policy: "mixed", governorate: "cairo", area: "maadi")
    give_sports(@provider, "football")
    ProviderPackage.create!(sport_id: sport_id("swimming"),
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

    assert_equal %w[sports package documents area], ProviderApp::ReviewStatus.missing(@provider)
  end

  test "trainer with gender_policy + package but only 2 docs still missing documents" do
    @branch.update!(gender_policy: "mixed", governorate: "cairo", area: "maadi")
    give_sports(@provider, "tennis")
    ProviderPackage.create!(sport_id: sport_id("swimming"),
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
    ProviderPackage.create!(sport_id: sport_id("swimming"),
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
      AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: provider, branch: branch, kind: "private", weekday: weekday,
                               start_time: "09:00", end_time: "10:00", published: true)
    end
  end

  def complete_academy(docs:)
    academy = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "incomplete"), "swimming")
    give_sports(GymUser.create!(provider: academy, name: "Owner", phone: "+201055500#{rand(100..999)}", is_owner: true, status: "active",
                    coaches: true), "swimming")
    Branch.create!(provider: academy, name: "Main", status: "active", gender_policy: "mixed", governorate: "giza", area: "october")
    ProviderPackage.create!(sport_id: sport_id("swimming"), provider: academy, name: "Group", duration_days: 30, price_piastres: 10_000,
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
    give_sports(academy.gym_users.first)
    # A3: with no sport, the only coach no longer holds swimming's set either.
    assert_equal %w[sports sport_documents], ProviderApp::ReviewStatus.missing(academy)
  end

  test "a private coach with two sports has a sports gap" do
    give_sports(@provider, "football", "tennis")
    assert_includes ProviderApp::ReviewStatus.missing(@provider), "sports"

    give_sports(@provider, "tennis")
    assert_not_includes ProviderApp::ReviewStatus.missing(@provider), "sports"
  end

  test "a gym never has a sports gap" do
    gym = Provider.create!(name: "Gym", kind: "gym", status: "incomplete")
    Branch.create!(provider: gym, name: "Main", status: "active")
    assert_not_includes ProviderApp::ReviewStatus.missing(gym), "sports"
  end
  test "a per-coach academy needs every coaching member to have a sport" do
    academy = complete_academy(docs: %w[id_front id_back commercial_registration])
    give_sports(academy, "swimming", "tennis", "football")
    owner = GymUser.create!(provider: academy, name: "Owner", phone: "+201055550001", is_owner: true, status: "active")
    coach = give_sports(GymUser.create!(provider: academy, name: "Sara", phone: "+201055550002", status: "invited"), "tennis")
    assert_equal %w[sports], ProviderApp::ReviewStatus.missing(academy)

    give_sports(owner, "football")
    assert_equal [], ProviderApp::ReviewStatus.missing(academy)

    coach.update!(status: "removed")
    give_sports(coach)
    assert_equal [], ProviderApp::ReviewStatus.missing(academy)
  end

  # A4 Task 9: submitting needs the academy's sports, not a coaching member.
  test "an academy with nobody coaching has no sports gap" do
    academy = complete_academy(docs: %w[id_front id_back commercial_registration])
    academy.gym_users.update_all(coaches: false)

    # A3: nobody coaching, nobody holds swimming's set either.
    assert_equal %w[sport_documents], ProviderApp::ReviewStatus.missing(academy)
  end

  test "weekly times aren't part of the review: they can wait until after it" do
    academy = complete_academy(docs: %w[id_front id_back commercial_registration])
    academy.availability_rules.delete_all
    assert_equal [], ProviderApp::ReviewStatus.missing(academy)
  end

  test "a package that fits no branch is a package_fit gap, a partial fit or no times is not" do
    ProviderPackage.create!(provider: @provider, name: "Basic", duration_days: 30, price_piastres: 10_000,
                            session_count: 12, booking_type: "private", party_size: 1, sport_id: sport_id("swimming"))
    assert_not_includes ProviderApp::ReviewStatus.missing(@provider), "package_fit"

    AvailabilityRule.create!(provider: @provider, branch: @branch, kind: "private", weekday: 0, start_time: "10:00",
                             end_time: "11:00", published: true, sport_id: sport_id("swimming"))
    assert_includes ProviderApp::ReviewStatus.missing(@provider), "package_fit"

    other = Branch.create!(provider: @provider, name: "Other", status: "active")
    [ 0, 2, 4 ].each do |d|
      AvailabilityRule.create!(provider: @provider, branch: other, kind: "private", weekday: d, start_time: "10:00",
                               end_time: "11:00", published: true, sport_id: sport_id("swimming"))
    end
    assert_not_includes ProviderApp::ReviewStatus.missing(@provider), "package_fit"
  end

  test "a gym never has a package_fit gap" do
    gym = Provider.create!(name: "Gym", kind: "gym", status: "incomplete")
    Branch.create!(provider: gym, name: "Gym Branch", status: "active")
    ProviderPackage.create!(sport_id: sport_id("swimming"), provider: gym, name: "Monthly", duration_days: 30, price_piastres: 10_000)
    assert_not_includes ProviderApp::ReviewStatus.missing(gym), "package_fit"
  end

  # ---- A3 Task 8: to submit, each sport the academy offers that has a per-coach set needs it uploaded by one holder.
  def academy_with(owner_coaches: true, hidden: false)
    academy = give_sports(Provider.create!(name: "Pool", kind: "academy", status: "incomplete", show_coaches: !hidden), :swimming)
    owner = academy.gym_users.create!(name: "Nour", phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", is_owner: true, coaches: owner_coaches, approval_status: "waiting")
    give_sports(owner, :swimming) if owner_coaches
    omar = academy.gym_users.create!(name: "Omar", phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", coaches: true, approval_status: "waiting")
    give_sports(omar, :swimming)
    [ academy, owner, omar ]
  end

  CARDS = [ "Lifeguard card", "Swim instructor card" ].freeze
  def card(name) = SportDocument.active.find_by!(sport_id: sport_id("swimming"), name_en: name)
  def files(member, *statuses, cards: CARDS)
    cards.zip(statuses).each do |name, status|
      SportDocumentFile.create!(sport_document: card(name), provider_id: member.provider_id, gym_user: member, file_key: "t/#{SecureRandom.uuid}.jpg", file_mime: "image/jpeg", status: status)
    end
  end
  def gap?(academy) = ProviderApp::ReviewStatus.missing(academy).include?("sport_documents")

  test "owner coaching swimming, no cards: gap; owner uploads both: none" do
    academy, owner, = academy_with
    assert gap?(academy)
    files(owner, "waiting", "waiting")
    assert_not gap?(academy)
  end

  test "hidden coaches: only Omar uploaded both is a gap; the owner, not coaching, uploaded both is none" do
    academy, owner, omar = academy_with(owner_coaches: false, hidden: true)
    files(omar, "waiting", "approved")
    assert gap?(academy)
    files(owner, "waiting", "waiting")
    assert_not gap?(academy)
  end

  test "owner not coaching, Omar uploaded both: none; split: gap" do
    academy, owner, omar = academy_with(owner_coaches: false)
    files(owner, "waiting", cards: CARDS.first(1))
    files(omar, "waiting", cards: CARDS.last(1))
    assert gap?(academy), "a split set"
    files(omar, "waiting", cards: CARDS.first(1))
    assert_not gap?(academy)
  end

  test "only rejected files: gap; approved with a newer rejected one: none" do
    academy, _, omar = academy_with(owner_coaches: false)
    files(omar, "rejected", "rejected")
    assert gap?(academy)
    SportDocumentFile.create!(sport_document: card(CARDS.first), provider_id: academy.id, gym_user: omar, file_key: "t/a.jpg", file_mime: "image/jpeg", status: "approved", created_at: 2.days.ago)
    SportDocumentFile.create!(sport_document: card(CARDS.last), provider_id: academy.id, gym_user: omar, file_key: "t/b.jpg", file_mime: "image/jpeg", status: "approved", created_at: 2.days.ago)
    assert_not gap?(academy)
  end

  test "a sport without a set is never a gap, and the details name the missing set" do
    academy, = academy_with(owner_coaches: false)
    give_sports(academy, :tennis)
    assert_not gap?(academy)
    give_sports(academy, :swimming, :tennis)
    details = ProviderApp::ReviewDetails.call(academy)
    assert_equal [ { sportId: sport_id("swimming"), documents: CARDS } ], details[:missingSportDocuments].map { { sportId: _1[:sportId], documents: _1[:documents].map { |d| d[:name][:en] } } }
  end

  # ---- A3 Task 9: the owner's own documents stay required (not duplicating review_details_test.rb:27).
  test "an academy with every step done but no commercial registration misses documents; with all three it does not" do
    academy = give_sports(Provider.create!(name: "Pool", kind: "academy", status: "incomplete"), :tennis)
    %w[id_front id_back].each { |kind| Document.create!(provider: academy, kind: kind, file_path: "x") }
    assert_includes ProviderApp::ReviewStatus.missing(academy), "documents"
    Document.create!(provider: academy, kind: "commercial_registration", file_path: "x")
    assert_not_includes ProviderApp::ReviewStatus.missing(academy), "documents"
  end

  test "a private coach without a certification misses documents" do
    %w[id_front id_back].each { |kind| Document.create!(provider: @provider, kind: kind, file_path: "x") }
    assert_includes ProviderApp::ReviewStatus.missing(@provider), "documents"
  end
end
