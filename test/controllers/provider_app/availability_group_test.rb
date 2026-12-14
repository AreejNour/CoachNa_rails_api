require "test_helper"

class ProviderApp::AvailabilityGroupTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "approved")
    @branch   = Branch.create!(provider: @provider, name: "Branch", status: "active")
    @owner    = GymUser.create!(provider: @provider, name: "Owner", phone: "+201099880021", password_hash: HASH,
                                is_owner: true, status: "active")
    @token = ProviderApp::AccessToken.sign(@owner.id)
  end

  def data = response.parsed_body["data"]
  def groups = @provider.availability_rules.where(kind: "group").order(:weekday)

  def put_group(**overrides)
    body = { ruleIds: [], branchId: @branch.id, coachId: nil, weekdays: [ 0, 2 ], startTime: "17:00", endTime: "18:00",
             audience: "women", seats: 4, memberSeats: 2 }.merge(overrides)
    put "/provider/availability/group", params: body, headers: { "Authorization" => "Bearer #{@token}" }, as: :json
  end

  def book(slot, count: 1)
    count.times do
      client = Client.create!(phone: "+2010777#{rand(10_000..99_999)}", password_hash: "x", full_name: "Booked Client")
      Booking.create!(client: client, slot: slot, provider: @provider, subscription_id: SecureRandom.uuid, party_size: 1, status: "booked")
    end
    slot.update!(booked_count: count)
  end

  def private_rule(start, finish, weekday: 0)
    ProviderApp::ScheduleRules.create!(@provider, { branch_id: @branch.id, coach_id: nil, kind: "private", weekday: weekday,
                                                   start_time: start, end_time: finish, audience: "mixed", published: true })
  end

  test "a group on two days: clients get the seats its members leave" do
    put_group
    assert_response :ok
    assert_equal [ [ 0, 2, 2, "women", true ], [ 2, 2, 2, "women", true ] ],
                 groups.map { [ _1.weekday, _1.capacity, _1.member_seats, _1.audience, _1.published ] }
    assert_equal [ 2 ], groups.first.session_slots.distinct.pluck(:capacity)
    assert_equal [ 0, 0, 0 ], data.values_at("keptBooked", "closedPrivate", "bookedPrivate")
    assert_equal [ 2, 2 ], data["rules"].first.values_at("capacity", "memberSeats")
  end

  test "a member leaving opens a seat in booked sessions too, never under what is booked" do
    put_group(weekdays: [ 0 ])
    rule = groups.sole
    slot = rule.session_slots.order(:starts_at).first
    book(slot, count: 2)

    put_group(ruleIds: [ rule.id ], weekdays: [ 0 ], memberSeats: 1)
    assert_response :ok
    assert_equal [ rule.id ], groups.pluck(:id)
    assert_equal [ 3 ], rule.session_slots.upcoming.distinct.pluck(:capacity)

    put_group(ruleIds: [ rule.id ], weekdays: [ 0 ], seats: 4, memberSeats: 4)
    assert_equal 0, rule.reload.capacity
    assert_equal 2, slot.reload.capacity
    assert_equal [ 0, 2 ], rule.session_slots.upcoming.distinct.pluck(:capacity).sort
  end

  test "days are added, kept and removed in one save; booked sessions stay and are counted" do
    put_group
    sunday, tuesday = groups.to_a
    book(tuesday.session_slots.order(:starts_at).first)

    put_group(ruleIds: [ sunday.id, tuesday.id ], weekdays: [ 0, 4 ])
    assert_response :ok
    assert_equal [ 0, 4 ], groups.pluck(:weekday)
    assert_equal sunday.id, groups.first.id
    assert_equal 1, data["keptBooked"]

    put_group(ruleIds: groups.pluck(:id), weekdays: [])
    assert_response :ok
    assert_empty groups
  end

  test "a new time counts the booked sessions left at the old one" do
    put_group(weekdays: [ 0 ])
    rule = groups.sole
    book(rule.session_slots.order(:starts_at).first)
    put_group(ruleIds: [ rule.id ], weekdays: [ 0 ], startTime: "19:00", endTime: "20:00")
    assert_equal 1, data["keptBooked"]
  end

  test "private time under the group closes; a booked private session stays and is reported" do
    under = private_rule("17:00", "18:00")
    beside = private_rule("18:00", "19:00")
    other_day = private_rule("17:00", "18:00", weekday: 5)
    book(under.session_slots.order(:starts_at).first)

    put_group(weekdays: [ 0 ], startTime: "16:30", endTime: "17:30")
    assert_equal [ 1, 1 ], data.values_at("closedPrivate", "bookedPrivate")
    assert_equal [ false, true, true ], [ under, beside, other_day ].map { _1.reload.published }
    assert_equal 1, under.session_slots.upcoming.count
  end

  test "bad input is refused and writes nothing" do
    [ { seats: 0 }, { seats: 4, memberSeats: 5 }, { memberSeats: -1 }, { weekdays: [] }, { weekdays: [ 0, 0 ] }, { weekdays: [ 7 ] },
      { startTime: "18:00", endTime: "17:00" }, { audience: "teens" } ].each do |bad|
      put_group(**bad)
      assert_response :bad_request, bad.inspect
    end
    other = Provider.create!(name: "Other", kind: "trainer", status: "approved")
    theirs = AvailabilityRule.create!(provider: other, branch: Branch.create!(provider: other, name: "B", status: "active"), kind: "group",
                                      weekday: 1, start_time: "10:00", end_time: "11:00", capacity: 5)
    put_group(ruleIds: [ theirs.id ])
    assert_response :not_found
    assert_empty groups
  end

  test "the weekly list says how many are booked in the next session" do
    put_group(weekdays: [ 0 ])
    book(groups.sole.session_slots.order(:starts_at).first)
    get "/provider/availability", headers: { "Authorization" => "Bearer #{@token}" }
    assert_equal [ 1, 2 ], data["rules"].sole.values_at("nextBooked", "memberSeats")
  end
end
