require "test_helper"

class ProviderApp::SportsTest < ActiveSupport::TestCase
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  test "an academy sends its own list: known keys, no duplicates, as ids" do
    assert_equal [ sport_id("padel"), sport_id("swimming") ], ProviderApp::Sports.parse(%w[padel swimming], kind: "academy")
    assert_equal [], ProviderApp::Sports.parse([], kind: "academy")
    assert_raises(ApiError) { ProviderApp::Sports.parse(%w[chess], kind: "academy") }
    assert_raises(ApiError) { ProviderApp::Sports.parse(%w[padel padel], kind: "academy") }
  end

  test "an academy is complete when every coaching member has a sport" do
    academy = Provider.create!(name: "Acad", kind: "academy", status: "incomplete")
    owner = GymUser.create!(provider: academy, name: "Owner", phone: "+201077700001", password_hash: HASH,
                            is_owner: true, status: "active", coaches: false)
    assert_not ProviderApp::Sports.complete?(academy), "nobody coaches"

    coach = give_sports(GymUser.create!(provider: academy, name: "Sara", phone: "+201077700002", status: "invited"), "tennis")
    assert ProviderApp::Sports.complete?(academy)

    owner.update!(coaches: true)
    give_sports(owner)
    assert_not ProviderApp::Sports.complete?(academy.reload), "the coaching owner has no sport"
    assert_equal "invited", coach.status
  end
end
