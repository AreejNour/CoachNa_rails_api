require "test_helper"
require "support/trips"
require "support/crowd"

# Who hears of a new sport document: read from that sport's places, against the query it replaces.
class Admin::SportDocumentsContextTest < ActiveSupport::TestCase
  include Trips

  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  # The query before 2026-12-22, word for word.
  OLD_OWNERS_SQL = <<~SQL.freeze
    SELECT o.* FROM gym_users o JOIN providers p ON p.id = o.provider_id
    WHERE o.is_owner AND o.status <> 'removed' AND p.kind = 'academy' AND p.status IN (:open) AND EXISTS (
      SELECT 1 FROM provider_sports ps WHERE ps.provider_id = p.id AND ps.sport_id = CAST(:sport AS uuid)
    )
  SQL

  setup do
    @swim = Sport.find_by!(key: "swimming")
    @padel = Sport.find_by!(key: "padel")
    @seq = 0
  end

  def old_owners(sport_id)
    sql = ActiveRecord::Base.sanitize_sql_array([ OLD_OWNERS_SQL, { sport: sport_id, open: ProviderApp::SportDocumentService::OPEN_STATUSES } ])
    ActiveRecord::Base.lease_connection.select_values(sql.sub("SELECT o.*", "SELECT o.id")).sort
  end

  def owners(sport_id) = Admin::SportDocumentsContext.owners_to_tell(sport_id).map(&:id).sort

  def place(kind: "academy", status: "approved", sports: [ @swim.id ])
    Provider.create!(name: "Place #{@seq += 1}", kind: kind, status: status).tap { _1.sport_ids = sports }
  end

  def person(provider, owner: true, status: "active")
    @seq += 1
    GymUser.create!(provider: provider, name: "Person #{@seq}", phone: format("+20100666%04d", @seq), password_hash: HASH,
                    is_owner: owner, status: status)
  end

  test "tells the same owners as today, fixed and random" do
    told = place
    person(told)
    two = place
    2.times { person(two) }
    person(place, status: "removed")
    person(place(sports: [ @padel.id ]))
    person(place(kind: "trainer"))
    %w[incomplete pending_review suspended rejected].each { person(place(status: _1)) }
    person(told, owner: false)

    random = Random.new(7)
    100.times do
      member_of = place(kind: %w[academy academy trainer].sample(random: random),
                        status: %w[approved approved incomplete pending_review suspended].sample(random: random),
                        sports: [ @swim.id, @padel.id ].sample(random.rand(0..2), random: random))
      random.rand(0..2).times { person(member_of, owner: random.rand < 0.8, status: %w[active active removed].sample(random: random)) }
    end

    [ @swim.id, @padel.id ].each { |sport| assert_equal old_owners(sport), owners(sport) }
    assert_operator owners(@swim.id).size, :>, 10
  end

  test "reads no whole table of coaches or places" do
    academy = place
    person(academy)
    crowd_client = Client.create!(phone: "+201099990002", password_hash: HASH, full_name: "Crowd", status: "active")
    Crowd.add(crowd_client, Subscription.create!(client_id: crowd_client.id, partner_type: "training", provider_id: academy.id, status: "active",
                                                 price_piastres: 100, commission_percent: 10, commission_piastres: 10,
                                                 starts_at: 1.day.ago, ends_at: 1.day.from_now, sessions_total: 1))
    scans = full_scans { Admin::SportDocumentsContext.owners_to_tell(@padel.id) } # the crowd's 3,000 places all teach padel
    assert_empty scans & %w[gym_users providers]
  end
end
