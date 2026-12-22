require "test_helper"
require "support/trips"
require "support/crowd"

# The coaches waiting for review, read from the waiting rows only, against the scope it replaces: the same coaches, in the
# same order, with the same place and sports.
class Admin::CoachApprovalContextTest < ActiveSupport::TestCase
  include Trips

  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @swim = Sport.find_by!(key: "swimming")
    @padel = Sport.find_by!(key: "padel")
    @doc = SportDocument.create!(sport: @swim, name_en: "Lifeguard", name_ar: "منقذ", from_academy_coach: true)
    @seq = 0
  end

  # The scope before 2026-12-22, word for word.
  def old_waiting
    GymUser.coaching.joins(:provider).where(providers: { kind: "academy", status: %w[pending_review approved] })
           .where("gym_users.approval_status = 'waiting' OR (gym_users.approval_status = 'approved' AND gym_users.id IN (?))",
                  SportDocumentFile.where(status: "waiting").where.not(gym_user_id: nil).select(:gym_user_id))
           .includes(:provider, coach_sports: :sport).order(:approval_waiting_since, :id).to_a
  end

  def waiting = Admin::CoachApprovalContext.waiting

  def place(kind: "academy", status: "approved") = Provider.create!(name: "Place #{@seq += 1}", kind: kind, status: status)

  def coach(provider, approval: "waiting", since: 1.day.ago, status: "active", coaches: true, sports: [ @swim.id ])
    @seq += 1
    GymUser.create!(provider: provider, name: "Coach #{@seq}", phone: format("+20100777%04d", @seq), password_hash: HASH,
                    status: status, coaches: coaches, approval_status: approval, approval_waiting_since: since)
           .tap { _1.sport_ids = sports }
  end

  # An approved academy coach already has an approved file of each document (test_helper): only a waiting one is new then.
  def file(provider, member, status: "waiting")
    found = SportDocumentFile.find_by(sport_document: @doc, provider: provider, gym_user: member, status: status) if status == "approved"
    found || SportDocumentFile.create!(sport_document: @doc, provider: provider, gym_user: member, file_key: "k#{@seq += 1}",
                                       file_mime: "image/jpeg", status: status)
  end

  def assert_same_as_today
    now = waiting
    before = old_waiting
    assert_equal before.map(&:id), now.map(&:id)
    assert_equal before.map { _1.provider.id }, now.map { _1.provider.id }
    assert_equal before.map(&:sport_keys), now.map(&:sport_keys)
    now
  end

  test "lists the same coaches, in the same order, as today" do
    academy = place
    first = coach(academy, since: 3.days.ago, sports: [ @swim.id, @padel.id ])
    with_file = coach(academy, approval: "approved", since: 2.days.ago)
    file(academy, with_file)
    done = coach(academy, approval: "approved")
    file(academy, done, status: "approved")
    tie = 1.day.ago.change(usec: 0)
    pair = [ coach(academy, since: tie), coach(academy, since: tie) ]

    now = assert_same_as_today
    assert_equal [ first.id, with_file.id, *pair.map(&:id).sort ], now.map(&:id)
    assert_equal %w[padel swimming].sort, now.first.sport_keys.sort
    assert now.all? { _1.association(:provider).loaded? && _1.association(:coach_sports).loaded? }
  end

  test "lists a coach once when both waiting and with a waiting file" do
    academy = place
    both = coach(academy)
    file(academy, both)
    assert_equal [ both.id ], assert_same_as_today.map(&:id)
  end

  test "ignores a waiting file that belongs to no coach" do
    academy = place
    file(academy, nil)
    assert_empty assert_same_as_today
  end

  test "keeps out the coaches today's queue keeps out" do
    coach(place(status: "incomplete"))
    coach(place(kind: "trainer"))
    coach(place, status: "removed")
    coach(place, coaches: false)
    rejected = coach(place, approval: "rejected")
    file(rejected.provider, rejected)
    assert_empty assert_same_as_today
  end

  test "matches today on random data" do
    random = Random.new(42)
    places = 20.times.map do
      place(kind: %w[academy academy academy trainer].sample(random: random),
            status: %w[approved approved pending_review incomplete suspended].sample(random: random))
    end
    200.times do
      member = coach(places.sample(random: random), approval: %w[waiting approved approved rejected].sample(random: random),
                                                    since: random.rand(1..500).hours.ago, status: %w[active active removed].sample(random: random),
                                                    coaches: random.rand < 0.9, sports: [ @swim.id, @padel.id ].sample(random.rand(0..2), random: random))
      file(member.provider, member, status: %w[waiting approved].sample(random: random)) if random.rand < 0.4
    end
    assert_operator assert_same_as_today.size, :>, 5
  end

  test "takes one query" do
    academy = place
    coach(academy)
    assert_equal 1, trips { waiting }.size
  end

  test "reads no whole table of coaches, places or coach sports" do
    academy = place
    coach(academy)
    crowd_client = Client.create!(phone: "+201099990001", password_hash: HASH, full_name: "Crowd", status: "active")
    crowd_sub = Subscription.create!(client_id: crowd_client.id, partner_type: "training", provider_id: academy.id, status: "active",
                                     price_piastres: 100, commission_percent: 10, commission_piastres: 10, starts_at: 1.day.ago,
                                     ends_at: 1.day.from_now, sessions_total: 1)
    Crowd.add(crowd_client, crowd_sub)
    # The crowd's coaches are made waiting (the column's default): as in the app, nearly all are decided.
    GymUser.where.not(provider_id: academy.id).update_all(approval_status: "approved")
    ActiveRecord::Base.lease_connection.execute("ANALYZE gym_users")
    scans = full_scans { waiting }
    assert_empty scans & %w[gym_users providers coach_sports]
  end
end
