require "test_helper"
require "support/sport_documents"
require "support/trips"

# A3 Task 2 (A1's hand-off): the sports whose per-coach set the academy's owner has not uploaded. Coaches may be hidden only
# when it is empty.
class ProviderApp::OwnerDocumentSetContextTest < ActiveSupport::TestCase
  include SportDocuments
  include Trips

  setup do
    SportDocument.active.where(sport_id: sport_id("padel"), from_academy_coach: true).update_all(archived_at: Time.current)
    @academy = give_sports(Provider.create!(kind: "academy", name: "Blue Wave", status: "approved"), :swimming, :padel, :tennis)
    @owner = @academy.gym_users.create!(name: "Nour", phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", approval_status: "waiting", is_owner: true, coaches: false)
    @tennis = sport_document("Tennis coach licence", sport: "tennis")
  end

  def missing(**opts) = ProviderApp::OwnerDocumentSetContext.missing_sports(provider_id: @academy.id, **opts).map(&:key)
  def swim_cards = [ swimming("Lifeguard card"), swimming("Swim instructor card") ]

  test "waiting files count as uploaded" do
    swim_cards.each { sport_file(@owner, _1, "waiting") }
    sport_file(@owner, @tennis, "approved")
    assert_equal [], missing
  end

  test "a card only rejected is missing" do
    sport_file(@owner, swim_cards[0], "waiting")
    sport_file(@owner, swim_cards[1], "rejected")
    sport_file(@owner, @tennis, "waiting")
    assert_equal [ "swimming" ], missing
  end

  test "an approved file with a newer rejected one counts" do
    sport_file(@owner, swim_cards[0], "approved")
    sport_file(@owner, swim_cards[1], "approved", created_at: 2.days.ago)
    sport_file(@owner, swim_cards[1], "rejected")
    sport_file(@owner, @tennis, "approved")
    assert_equal [], missing
  end

  test "sports in position order, padel without documents never listed, sport_ids limits the check" do
    assert_equal %w[swimming tennis].sort_by { |key| Sport.find_by!(key: key).position }, missing
    assert_equal [ "tennis" ], missing(sport_ids: [ sport_id("tennis") ])
    assert_equal [], missing(sport_ids: [ sport_id("padel") ])
  end

  test "another member's files never count, a rejected owner gets every sport with a set" do
    omar = @academy.gym_users.create!(name: "Omar", phone: "+2010#{rand(10_000_000..99_999_999)}", status: "active", approval_status: "waiting", coaches: true)
    swim_cards.each { sport_file(omar, _1, "approved") }
    sport_file(@owner, @tennis, "approved")
    assert_equal [ "swimming" ], missing
    swim_cards.each { sport_file(@owner, _1, "approved") }
    @owner.update_columns(approval_status: "rejected")
    assert_equal 2, missing.size
  end

  test "one query" do
    assert_equal 1, trips { missing }.size
  end
end
