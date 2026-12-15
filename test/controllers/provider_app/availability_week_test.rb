require "test_helper"

class ProviderApp::AvailabilityWeekTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "approved")
    @branch   = Branch.create!(provider: @provider, name: "Branch", status: "active")
    @owner    = GymUser.create!(provider: @provider, name: "Owner", phone: "+201099880011", password_hash: HASH,
                                is_owner: true, status: "active")
    @token = ProviderApp::AccessToken.sign(@owner.id)
  end

  def data = response.parsed_body["data"]

  def body(**overrides)
    { branchId: @branch.id, coachId: nil, sessionMinutes: 60, audience: "mixed",
      days: [ { weekday: 0, ranges: [ { start: "17:00", end: "21:00" } ] },
              { weekday: 4, ranges: [ { start: "09:00", end: "12:00" }, { start: "17:00", end: "20:00" } ] } ],
      busy: [ { weekday: 0, start: "18:00" } ] }.merge(overrides)
  end

  def put_week(params, token: @token)
    put "/provider/availability/week", params: params, headers: { "Authorization" => "Bearer #{token}" }, as: :json
  end

  def private_rules(branch = @branch) = @provider.availability_rules.where(branch_id: branch.id, kind: "private")

  def rule_at(weekday, start, branch: @branch)
    private_rules(branch).find_by(weekday: weekday, start_time: start)
  end

  def book(slot)
    client = Client.create!(phone: "+2010888#{rand(10_000..99_999)}", password_hash: "x", full_name: "Booked Client")
    Booking.create!(client: client, slot: slot, provider: slot.provider, subscription_id: SecureRandom.uuid, party_size: 1, status: "booked")
  end

  test "saves a fresh week, busy pieces unpublished and without slots" do
    put_week(body)

    assert_response :ok
    assert_equal 10, private_rules.count
    assert_equal 10, data["rules"].size
    assert_equal 0, data["keptBooked"]
    busy = rule_at(0, "18:00")
    assert_not busy.published
    assert_equal 0, busy.session_slots.count
    assert_equal 9, private_rules.where(published: true).count
    assert rule_at(0, "17:00").session_slots.count.positive?
  end

  test "each range can be for other people, and changing it keeps the session and its booked slot" do
    days = ->(evening) { [ { weekday: 0, ranges: [ { start: "09:00", end: "11:00", audience: "women" }, { start: "17:00", end: "18:00", audience: evening } ] } ] }
    put_week(body(days: days.("men"), busy: []))
    assert_response :ok
    assert_equal %w[women women men], private_rules.order(:start_time).pluck(:audience)
    evening = rule_at(0, "17:00")
    booked = evening.session_slots.order(:starts_at).first
    book(booked)
    booked.update!(booked_count: 1)

    put_week(body(days: days.("kids"), busy: []))
    assert_equal "kids", evening.reload.audience
    assert_equal "men", booked.reload.audience
    assert_equal [ "kids" ], evening.session_slots.upcoming.where.not(id: booked.id).distinct.pluck(:audience)

    put_week(body(days: days.("teens"), busy: []))
    assert_response :bad_request
  end

  test "private time under the coach's group is saved closed" do
    ProviderApp::ScheduleRules.create!(@provider, { branch_id: @branch.id, coach_id: nil, kind: "group", weekday: 0, start_time: "18:00",
                                                   end_time: "19:00", capacity: 5, audience: "mixed", published: true })
    put_week(body(busy: []))
    assert_response :ok
    assert_equal [ true, false, true, true ], %w[17:00 18:00 19:00 20:00].map { rule_at(0, _1).published }
  end

  test "re-saving the identical body keeps ids, notes and audience" do
    put_week(body)
    kept = rule_at(0, "17:00")
    kept.update!(note: "Bring a mat", audience: "women")
    ids = private_rules.pluck(:id).sort

    put_week(body)

    assert_response :ok
    assert_equal ids, private_rules.pluck(:id).sort
    assert_equal "Bring a mat", kept.reload.note
    assert_equal "women", kept.audience
  end

  test "removing a day keeps booked future slots and counts them" do
    put_week(body)
    rule = rule_at(0, "17:00")
    slot = rule.session_slots.upcoming.order(:starts_at).first
    booking = book(slot)

    put_week(body(days: [ { weekday: 4, ranges: [ { start: "09:00", end: "12:00" } ] } ]))

    assert_response :ok
    assert_equal 1, data["keptBooked"]
    assert_nil AvailabilityRule.find_by(id: rule.id)
    assert SessionSlot.exists?(slot.id)
    assert_equal slot.id, booking.reload.slot_id
  end

  test "busying a piece with a booked slot counts it too" do
    put_week(body)
    book(rule_at(0, "17:00").session_slots.upcoming.first)

    put_week(body(busy: [ { weekday: 0, start: "17:00" }, { weekday: 0, start: "18:00" } ]))

    assert_equal 1, data["keptBooked"]
    assert_not rule_at(0, "17:00").published
  end

  test "a piece overlapping the same coach's published rule at another branch is unpublished" do
    other = Branch.create!(provider: @provider, name: "B", status: "active")
    AvailabilityRule.create!(provider: @provider, branch: other, kind: "private", weekday: 0,
                             start_time: "17:30", end_time: "18:30", published: true)

    put_week(body(busy: []))

    assert_not rule_at(0, "17:00").published
    assert_not rule_at(0, "18:00").published
    assert rule_at(0, "19:00").published
  end

  test "a group rule at another branch also makes a clashing piece busy" do
    other = Branch.create!(provider: @provider, name: "B", status: "active")
    AvailabilityRule.create!(provider: @provider, branch: other, kind: "group", weekday: 0,
                             start_time: "19:00", end_time: "20:00", capacity: 8, published: true)

    put_week(body(busy: []))

    assert_not rule_at(0, "19:00").published
    assert rule_at(0, "20:00").published
  end

  test "a rule stored under the owner's gym_user id at another branch clashes for the owner" do
    other = Branch.create!(provider: @provider, name: "B", status: "active")
    AvailabilityRule.create!(provider: @provider, branch: other, kind: "private", weekday: 0, coach_id: @owner.id,
                             start_time: "19:00", end_time: "20:00", published: true)

    put_week(body(busy: []))

    assert_not rule_at(0, "19:00").published
  end

  test "the branch row is locked for the save" do
    sql = []
    sub = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, p| sql << p[:sql] }
    put_week(body)
    ActiveSupport::Notifications.unsubscribe(sub)

    assert sql.any? { _1.include?('FROM "branches"') && _1.include?("FOR NO KEY UPDATE") }
  end

  test "a created piece inherits the audience of the legacy rule covering it" do
    @provider.availability_rules.create!(branch: @branch, kind: "private", weekday: 0, start_time: "17:00", end_time: "21:00",
                                         audience: "women", published: false)

    put_week(body(busy: [], days: [ { weekday: 0, ranges: [ { start: "17:00", end: "21:00" } ] },
                                    { weekday: 2, ranges: [ { start: "09:00", end: "10:00" } ] } ]))

    assert_response :ok
    sunday = private_rules.where(weekday: 0)
    assert_equal 4, sunday.count
    assert sunday.all? { _1.audience == "women" }
    assert_equal "mixed", rule_at(2, "09:00").audience
  end

  test "days: [] removes every private rule of the coach at the branch" do
    put_week(body)
    assert private_rules.exists?

    put_week(body(days: [], busy: []))

    assert_response :ok
    assert_equal 0, private_rules.count
    assert_equal [], data["rules"]
  end

  test "SlotGenerator upcoming lock is taken before the branch lock" do
    put_week(body)
    sql = []
    sub = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, p| sql << p[:sql] if p[:sql].match?(/FOR (NO KEY )?UPDATE/) }
    put_week(body)
    ActiveSupport::Notifications.unsubscribe(sub)

    branch_at = sql.index { _1.include?('FROM "branches"') }
    other_at = sql.index { !_1.include?('FROM "branches"') }
    assert branch_at
    assert other_at, "expected a slots lock"
    assert other_at < branch_at
  end

  test "a new open slot never overlaps a booked session of the same coach" do
    put_week(body(busy: []))
    booked_slot = rule_at(0, "17:00").session_slots.upcoming.order(:starts_at).first
    booking = book(booked_slot)

    put_week(body(sessionMinutes: 45, busy: []))

    assert_response :ok
    assert_equal "booked", booking.reload.status
    assert_equal booked_slot.id, booking.slot_id
    clashing = @provider.session_slots.open.where("starts_at < ? AND ? < ends_at", booked_slot.ends_at, booked_slot.starts_at)
                        .where.not(id: booked_slot.id)
    assert_empty clashing
    assert_equal "cancelled", rule_at(0, "17:00").session_slots.find_by(starts_at: booked_slot.starts_at)&.status
    assert_equal "open", rule_at(0, "18:30").session_slots.upcoming.first.status
  end

  test "a group rule at the branch is untouched" do
    group = AvailabilityRule.create!(provider: @provider, branch: @branch, kind: "group", weekday: 2,
                                     start_time: "10:00", end_time: "11:00", capacity: 8)

    put_week(body)

    assert AvailabilityRule.exists?(group.id)
  end

  test "sessionMinutes updates the branch" do
    put_week(body(sessionMinutes: 45))

    assert_response :ok
    assert_equal 45, @branch.reload.session_minutes
    assert_equal 45, rule_at(0, "17:00").then { (_1.end_time - _1.start_time) / 60 }
  end

  test "a locked provider audience forces new pieces" do
    @provider.update!(audience: "women")

    put_week(body(audience: "mixed"))

    assert_response :ok
    assert_equal 10, private_rules.count
    assert private_rules.all? { _1.audience == "women" }
  end

  test "kids audience is accepted" do
    put_week(body(audience: "kids"))

    assert_response :ok
    assert private_rules.all? { _1.audience == "kids" }
  end

  test "the owner's rules with the owner's own coach id count as the owner's" do
    put_week(body(coachId: @owner.id))
    ids = private_rules.pluck(:id).sort

    put_week(body(coachId: nil))

    assert_equal ids, private_rules.pluck(:id).sort
  end

  test "under review is 409" do
    @provider.update!(status: "under_review")

    put_week(body)

    assert_response :conflict
    assert_equal "schedule not editable in current state", response.parsed_body["error"]
  end

  test "invalid body is rejected and changes nothing" do
    put_week(body)
    before = private_rules.pluck(:id).sort

    put_week(body(days: [ { weekday: 0, ranges: [ { start: "17:00", end: "19:00" }, { start: "18:30", end: "21:00" } ] } ]))

    assert_response :bad_request
    assert_equal before, private_rules.pluck(:id).sort
  end

  test "a failure mid-save rolls everything back" do
    put_week(body)
    before = private_rules.pluck(:id).sort
    original = ProviderApp::ScheduleRules.method(:create!)
    ProviderApp::ScheduleRules.define_singleton_method(:create!) { |*| raise ActiveRecord::RecordInvalid }
    begin
      put_week(body(sessionMinutes: 30))
      assert_not response.successful?
    ensure
      ProviderApp::ScheduleRules.define_singleton_method(:create!, original)
    end
    assert_equal before, private_rules.pluck(:id).sort
    assert_equal 60, @branch.reload.session_minutes
  end

  test "requires auth" do
    put "/provider/availability/week", params: body, as: :json
    assert_response :unauthorized
  end

  # --- academy ---
  def academy_setup
    @acad = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved", sports: %w[swimming])
    @main = Branch.create!(provider: @acad, name: "Main", status: "active")
    @zayed = Branch.create!(provider: @acad, name: "Zayed", status: "active")
    @acad_owner = GymUser.create!(provider: @acad, name: "Owner", phone: "+201012360099", password_hash: HASH,
                                  is_owner: true, coaches: true, status: "active")
    @sara = GymUser.create!(provider: @acad, name: "Sara", phone: "+201012360001", password_hash: HASH,
                            coaches: true, status: "active")
    @sara.coach_branches.create!(branch_id: @main.id)
    @acad_owner.coach_branches.create!(branch_id: @main.id)
  end

  test "owner saving for a coach not at the branch is 409" do
    academy_setup
    put_week(body(branchId: @zayed.id, coachId: @sara.id), token: ProviderApp::AccessToken.sign(@acad_owner.id))

    assert_response :conflict
    assert_equal "coach not at this branch", response.parsed_body["error"]
  end

  test "owner saves hours for an assigned coach" do
    academy_setup
    put_week(body(branchId: @main.id, coachId: @sara.id), token: ProviderApp::AccessToken.sign(@acad_owner.id))

    assert_response :ok
    assert_equal 10, @acad.availability_rules.where(coach_id: @sara.id).count
  end

  test "an academy coach is forbidden" do
    academy_setup
    put_week(body(branchId: @main.id, coachId: @sara.id), token: ProviderApp::AccessToken.sign(@sara.id))

    assert_response :forbidden
  end
end
