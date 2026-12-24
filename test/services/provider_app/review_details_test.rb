require "test_helper"

class ProviderApp::ReviewDetailsTest < ActiveSupport::TestCase
  setup do
    @academy = Provider.create!(name: "Academy", kind: "academy", status: "incomplete")
    @main = Branch.create!(provider: @academy, name: "Maadi Pool", status: "active")
    @owner = person("Owner", is_owner: true, coaches: false)
  end

  def details(provider = @academy) = ProviderApp::ReviewDetails.call(provider.reload)
  def names(key) = details[key].map { _1[:name] }

  def person(name, sports: [], **over)
    @phones = (@phones || 0) + 1
    user = GymUser.create!({ provider: @academy, name: name, phone: "+20105777000#{@phones}", status: "active", coaches: true }.merge(over))
    sports.any? ? give_sports(user, *sports) : user
  end

  def add_time(coach, branch: @main, published: true, weekday: 1)
    AvailabilityRule.create!(provider: @academy, branch: branch, coach_id: coach&.id, kind: "private", weekday: weekday,
                             start_time: "09:00", end_time: "10:00", published: published, sport_id: sport_id("swimming"))
  end

  test "names the documents still missing" do
    Document.create!(provider: @academy, kind: "id_front", file_path: "x")
    Document.create!(provider: @academy, kind: "certification", file_path: "x")
    assert_equal %w[id_back commercial_registration], details[:missingDocuments]
    assert_equal 1, details[:summary][:documents]

    trainer = Provider.create!(name: "Trainer", kind: "trainer", status: "incomplete")
    assert_equal %w[id_front id_back certification], details(trainer)[:missingDocuments]
  end

  test "names the coaches without a sport of their own; the academy's list doesn't count for them" do
    mona = person("Mona")
    person("Ahmed", sports: %w[tennis])
    assert_equal %w[Mona], names(:coachesWithoutSport)
    assert_equal %w[tennis], details[:summary][:sports]

    give_sports(@academy, "swimming")
    assert_equal %w[Mona], names(:coachesWithoutSport)
    assert_equal %w[swimming tennis], details[:summary][:sports]

    give_sports(mona, "football")
    assert_empty names(:coachesWithoutSport)
    assert_equal %w[swimming football tennis], details[:summary][:sports]
  end

  test "names the coaches clients can't book yet" do
    mona = person("Mona")
    ahmed = person("Ahmed")
    hidden = Branch.create!(provider: @academy, name: "Hidden", status: "hidden")
    add_time(mona, published: false)
    add_time(mona, branch: hidden)
    add_time(ahmed)
    assert_equal %w[Mona], names(:coachesWithoutSessions)

    @owner.update!(coaches: true)
    assert_equal %w[Owner Mona], names(:coachesWithoutSessions)
    add_time(@owner) # the owner's own carry the owner's id (A4)
    assert_equal %w[Mona], names(:coachesWithoutSessions)
    assert_equal 2, details[:summary][:weeklySessions]
  end

  test "names a package that fits nowhere" do
    add_time(person("Mona", sports: %w[swimming]), weekday: 0)
    [ [ "8 sessions", 8 ], [ "2 sessions", 2 ] ].each do |name, count|
      ProviderPackage.create!(provider: @academy, name: name, duration_days: 30, price_piastres: 10_000,
                              session_count: count, booking_type: "private", party_size: 1, sport_id: sport_id("swimming"))
    end
    assert_equal [ "8 sessions" ], details[:packagesNotFitting]
    assert_equal 2, details[:summary][:packages]
  end

  test "counts open branches only" do
    Branch.create!(provider: @academy, name: "Hidden", status: "hidden")
    assert_equal [ [ "Maadi Pool" ], @main.id ], [ details[:summary][:branches], details[:branchId] ]
    @main.update!(status: "hidden")
    assert_equal [ [], nil ], [ details[:summary][:branches], details[:branchId] ]
  end

  test "a gym has no details" do
    assert_nil details(Provider.create!(name: "Gym", kind: "gym", status: "incomplete"))
  end
end
