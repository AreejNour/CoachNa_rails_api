require "test_helper"

class SportTest < ActiveSupport::TestCase
  # The seeded ids are fixed: md5('coachna-sport:' || key)::uuid.
  def fixed_id(key)
    hex = Digest::MD5.hexdigest("coachna-sport:#{key}")
    [ hex[0, 8], hex[8, 4], hex[12, 4], hex[16, 4], hex[20, 12] ].join("-")
  end

  def assert_invalid(&block)
    error = assert_raises(ApiError, &block)
    assert_equal 400, error.status
  end

  test "id_of! turns a key into its fixed id" do
    assert_equal fixed_id("padel"), ProviderApp::Sports.id_of!("padel")
  end

  test "id_of! refuses an unknown key with a 400" do
    assert_invalid { ProviderApp::Sports.id_of!("chess") }
  end

  test "ids_of! keeps the order sent, in one query" do
    queries = 0
    counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" }
    ids = ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
      ProviderApp::Sports.ids_of!(%w[yoga padel])
    end
    assert_equal [ fixed_id("yoga"), fixed_id("padel") ], ids
    assert_equal 1, queries
  end

  test "an academy may send several sports" do
    assert_equal [ fixed_id("padel"), fixed_id("swimming") ], ProviderApp::Sports.parse(%w[padel swimming], kind: "academy")
  end

  test "an academy may not send the same sport twice" do
    assert_invalid { ProviderApp::Sports.parse(%w[padel padel], kind: "academy") }
  end

  test "a private coach sends exactly one sport" do
    assert_equal [ fixed_id("tennis") ], ProviderApp::Sports.parse(%w[tennis], kind: "trainer")
    assert_invalid { ProviderApp::Sports.parse(%w[tennis padel], kind: "trainer") }
    assert_invalid { ProviderApp::Sports.parse(%w[chess], kind: "trainer") }
  end

  test "a coach has 0 to 5 sports" do
    assert_equal [], ProviderApp::Sports.parse_coach([])
    assert_equal 5, ProviderApp::Sports.parse_coach(%w[yoga padel tennis football swimming]).size
    assert_invalid { ProviderApp::Sports.parse_coach(%w[yoga padel tennis football swimming fitness]) }
  end

  test "a coach's sport keys and ids come in position order, and sport_ids= replaces them" do
    provider = Provider.create!(name: "Coach", kind: "trainer", status: "incomplete")
    member = GymUser.create!(provider: provider, name: "Sara", phone: "+201066661234", status: "invited")

    member.sport_ids = [ fixed_id("yoga"), fixed_id("padel"), fixed_id("swimming") ]
    assert_equal %w[swimming padel yoga], member.reload.sport_keys
    assert_equal [ fixed_id("swimming"), fixed_id("padel"), fixed_id("yoga") ], member.sport_ids

    member.sport_ids = [ fixed_id("tennis") ]
    assert_equal %w[tennis], GymUser.includes(coach_sports: :sport).find(member.id).sport_keys
  end

  test "a place's sport keys follow position order" do
    provider = Provider.create!(name: "Coach", kind: "trainer", status: "incomplete")
    provider.sport_ids = [ fixed_id("padel") ]
    assert_equal %w[padel], provider.reload.sport_keys
  end

  test "sports come in position order" do
    assert_equal %w[swimming football padel], Sport.ordered.limit(3).pluck(:key)
  end
end
