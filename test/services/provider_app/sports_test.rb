require "test_helper"

class ProviderApp::SportsTest < ActiveSupport::TestCase
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  test "an academy sends its own list: known keys, no duplicates, as ids" do
    assert_equal [ sport_id("padel"), sport_id("swimming") ], ProviderApp::Sports.parse(%w[padel swimming], kind: "academy")
    assert_raises(ApiError) { ProviderApp::Sports.parse([], kind: "academy") }
    assert_raises(ApiError) { ProviderApp::Sports.parse(%w[chess], kind: "academy") }
    assert_raises(ApiError) { ProviderApp::Sports.parse(%w[padel padel], kind: "academy") }
  end

  test "an academy is complete when it has its own list and every coaching member (if any) has a sport" do
    academy = give_sports(Provider.create!(name: "Acad", kind: "academy", status: "incomplete"), "tennis")
    owner = GymUser.create!(provider: academy, name: "Owner", phone: "+201077700001", password_hash: HASH,
                            is_owner: true, status: "active", coaches: false)
    # A4 Task 9: an academy may submit with no coaching member yet (it adds coaches later, or picks one per booked session).
    assert ProviderApp::Sports.complete?(academy), "nobody coaches yet"

    coach = give_sports(GymUser.create!(provider: academy, name: "Sara", phone: "+201077700002", status: "invited"), "tennis")
    assert ProviderApp::Sports.complete?(academy)

    owner.update!(coaches: true)
    give_sports(owner)
    assert_not ProviderApp::Sports.complete?(academy.reload), "the coaching owner has no sport"
    assert_equal "invited", coach.status
  end

  test "an academy with an empty own list is not complete, and review asks for its sports" do
    academy = Provider.create!(name: "Acad", kind: "academy", status: "incomplete")
    GymUser.create!(provider: academy, name: "Owner", phone: "+201077700003", password_hash: HASH,
                    is_owner: true, status: "active", coaches: false)
    give_sports(GymUser.create!(provider: academy, name: "Sara", phone: "+201077700004", status: "invited"), "tennis")

    assert_not ProviderApp::Sports.complete?(academy)
    assert_includes ProviderApp::ReviewStatus.missing(academy), "sports"
  end
end
