require "test_helper"
require "support/trips"
require_relative "../../support/replacement_fixtures"

# "Can't run this session?": a new time (with another coach or branch if wanted) or another coach, and what
# happens to each client. Columns, notices and old rules of a plain move are in session_reschedules_controller_test.
class ProviderApp::CantRunSessionTest < ActionDispatch::IntegrationTest
  include Trips

  include ReplacementFixtures

  setup do
    travel_to Time.utc(2030, 12, 1, 10, 0)
    build_academy
    @zamalek = Branch.create!(provider: @academy, name: "Zamalek", status: "active")
    [ @sara, @lina ].each { CoachBranch.create!(gym_user: _1, branch: @branch) }
    @start = Time.utc(2030, 12, 5, 15, 0)
    @new = Time.utc(2030, 12, 8, 16, 0)
    @slot = session(@start, kind: "group", coach: @sara, capacity: 6)
  end

  teardown { travel_back }

  def data = response.parsed_body["data"]
  def error = response.parsed_body["error"]

  def session(at, kind: "private", coach: nil, branch: @branch, capacity: 1, **attrs)
    SessionSlot.create!({ provider: @academy, branch: branch, kind: kind, coach_id: coach&.id, starts_at: at, ends_at: at + 1.hour, capacity: capacity,
                          sport_id: sport_id("swimming") }.merge(attrs))
  end

  def book(slot = @slot, name: "Nour Ali", sub: nil, status: "booked", client: nil)
    client ||= make_client(name)
    sub ||= make_sub(client)
    slot.update!(booked_count: slot.booked_count + 1)
    Booking.create!(client: client, slot: slot, provider: @academy, subscription_id: sub.id, party_size: 1, status: status)
  end

  def move(slot = @slot, at: @new, **body)
    post "/provider/sessions/#{slot.id}/reschedule", params: { startsAt: at.iso8601 }.merge(body), headers: auth(@owner), as: :json
  end

  def check(slot = @slot, at: @new, **query)
    get "/provider/sessions/#{slot.id}/move_check", params: { startsAt: at.iso8601 }.merge(query), headers: auth(@owner)
  end

  # The notification requests written (Notify.row); Node words and sends them (src/notify/catalog/sessions.ts, whose tests hold the words).
  def requests = OutboxMessage.where(kind: "notify").order(:created_at).map(&:payload)
  def told(client, type = nil) = requests.select { _1.dig("to", "id") == client.id && (type.nil? || _1["type"] == type) }

  # ---------------------------------------------------------------- when

  test "with clients in it the new time is 24 hours to 30 days ahead; empty, an hour is enough" do
    move at: 2.hours.from_now
    assert_response :ok
    @slot.update!(starts_at: @start, ends_at: @start + 1.hour)
    book
    [ 23.hours.from_now, 31.days.from_now ].each do |at|
      move at: at
      assert_equal [ 400, "invalid time" ], [ response.status, error ]
    end
    move at: 25.hours.from_now
    assert_response :ok
  end

  test "someone still paying counts as a client for the notice" do
    book(status: "pending_payment")
    move at: 3.hours.from_now
    assert_response :bad_request
  end

  # ---------------------------------------------------------------- each client

  test "clients who can come are moved, and asked again with every reminder" do
    booking = book
    booking.update!(coming: "yes", coming_answered_at: Time.current, confirm_first_reminded_at: Time.current, confirm_day_reminded_at: Time.current,
                    confirm_reminded_at: Time.current)
    move note: "Pool closed"
    assert_response :ok
    assert_equal [ { "id" => booking.id, "name" => "Nour", "moved" => true } ], data["clients"]
    booking.reload
    assert_equal "booked", booking.status
    assert_equal [ nil ] * 5, booking.values_at(:coming, :coming_answered_at, :confirm_first_reminded_at, :confirm_day_reminded_at, :confirm_reminded_at)
    assert_equal 3, Subscription.find(booking.subscription_id).sessions_used
  end

  test "a package that ends before the new time: the session goes back with 7 more days, and they are asked to choose" do
    stays = book(name: "Mona Said")
    client = make_client("Dina Adel")
    sub = make_sub(client, used: 3, ends_at: Time.utc(2030, 12, 7))
    leaves = book(client: client, sub: sub)

    check
    assert_equal({ "moving" => 1, "packageEnds" => 1, "busy" => 0, "refunds" => 0 }, data)
    move note: "Pool closed"
    assert_response :ok
    assert_equal({ "Mona" => true, "Dina" => false }, data["clients"].to_h { [ _1["name"], _1["moved"] ] })
    assert_equal 2, data["notified"]
    assert_equal 1, @slot.reload.booked_count
    assert_equal "booked", stays.reload.status

    leaves.reload
    assert_equal %w[cancelled staff], [ leaves.status, leaves.cancelled_by ]
    assert_equal [ @start.iso8601, "Main", "Sara Coach" ], leaves.left_session.values_at("startsAt", "branchName", "coachName")
    assert_equal 2, sub.reload.sessions_used
    assert_operator sub.ends_at, :>=, 7.days.from_now - 1.second

    asked = told(client).sole
    assert_equal [ "session.choose_time.client", %w[in_app push email], { "slotId" => @slot.id, "bookingId" => leaves.id } ],
                 asked.values_at("type", "channels", "refs")
    assert_equal({ "startsAt" => @new.utc.iso8601(3), "oldStartsAt" => @start.utc.iso8601(3), "oldBranchId" => @branch.id, "why" => "package_ends",
                   "outcome" => { "type" => "package", "left" => 6, "total" => 8 }, "note" => "Pool closed" }, asked["facts"])

    get "/provider/sessions?days=30", headers: auth(@owner)
    row = data["sessions"].sole
    assert_equal [ [ "Mona" ], [ "Dina" ] ], [ row["bookings"], row["leftClients"] ].map { |l| l.map { _1["clientFirstName"] } }
  end

  test "a client who already has a session then: a paid single session goes to a refund review" do
    client = make_client("Dina Adel")
    book(session(@new + 30.minutes, kind: "group", coach: @lina, capacity: 5), client: client)
    single = make_sub(client, package: false)
    payment = pay(single)
    book(client: client, sub: single)
    check
    assert_equal({ "moving" => 0, "packageEnds" => 0, "busy" => 1, "refunds" => 1 }, data)
    move
    assert_response :ok
    assert_not_nil payment.reload.refund_needed_at
    facts = told(client, "session.choose_time.client").sole["facts"]
    assert_equal [ "busy", { "type" => "refund", "amountPiastres" => 25_000 } ], facts.values_at("why", "outcome")
    assert_equal [ 0, "open" ], [ @slot.reload.booked_count, @slot.status ]
  end

  test "a child's other session doesn't hold the parent back" do
    client = make_client
    child = ClientChild.create!(client_id: client.id, first_name: "Ali", date_of_birth: Date.new(2022, 1, 1), gender: "male")
    book(session(@new, kind: "group", coach: @lina, capacity: 5), client: client).update!(child_id: child.id)
    book(client: client)
    move
    assert_equal [ true ], data["clients"].map { _1["moved"] }
  end

  test "someone paying keeps the seat if they can come, else it is released before they pay" do
    keeps = book(name: "Mona Said", status: "pending_payment")
    client = make_client("Dina Adel")
    sub = make_sub(client, used: 0, ends_at: Time.utc(2030, 12, 7), status: "pending_payment")
    loses = book(client: client, sub: sub, status: "pending_payment")
    move
    assert_response :ok
    assert_equal "pending_payment", keeps.reload.status
    assert_equal [ "cancelled", nil, nil ], [ loses.reload.status, loses.cancelled_by, loses.left_session ], "a released hold, as when it runs out"
    assert_equal [ 0, "pending_payment" ], [ sub.reload.sessions_used, sub.status ], "nothing was taken, so nothing goes back"
    assert_equal 1, @slot.reload.booked_count
    asked = told(client, "session.choose_time.client").sole
    # Still paying: no email (nothing was booked), and Node says the seat is no longer held.
    assert_equal [ %w[in_app push], true, { "slotId" => @slot.id } ], [ asked["channels"], asked.dig("facts", "paying"), asked["refs"] ]
  end

  # ---------------------------------------------------------------- another coach or branch with it

  test "the coach and the branch can change with the time, and clients are told" do
    client = book.client
    move coachId: @lina.id, branchId: @zamalek.id
    assert_response :ok
    @slot.reload
    assert_equal [ @lina.id, @zamalek.id, "Sara Coach", "swimming" ], [ @slot.coach_id, @slot.branch_id, @slot.coach_changed_from_name, @slot.sport_key ]
    facts = told(client, "session.rescheduled.client").sole["facts"]
    assert_equal [ @branch.id, @zamalek.id, @lina.id, @lina.id ], facts.values_at("oldBranchId", "branchId", "coachId", "newCoachId")
    staff = requests.select { _1.dig("to", "type") == "provider" }
    assert_equal [ [ "session.assigned.staff", @lina.id ], [ "session.unassigned.staff", @sara.id ] ], staff.map { [ _1["type"], _1.dig("to", "id") ] }
    assert_equal [ @new.utc.iso8601(3), @zamalek.id ], staff.first["facts"].values_at("startsAt", "branchId")
  end

  test "to the owner it is stored with the owner's id (A4); a stranger, another sport or another place is refused" do
    give_sports(@academy)
    give_sports(@owner, "swimming")
    give_sports(@lina, "football")
    move coachId: @lina.id
    assert_equal [ 400, "invalid coach" ], [ response.status, error ]
    move coachId: SecureRandom.uuid
    assert_response :bad_request
    elsewhere = Branch.create!(provider: Provider.create!(name: "Other", kind: "academy", status: "approved"), name: "X", status: "active")
    move branchId: elsewhere.id
    assert_equal [ 400, "branch not found" ], [ response.status, error ]
    move coachId: @owner.id
    assert_response :ok
    assert_equal @owner.id, @slot.reload.coach_id
  end

  # ---------------------------------------------------------------- when a coach is free

  test "an empty private time is free and is used up; a booked one, someone paying and a group are not" do
    empty = session(@new + 30.minutes, coach: @sara, branch: @zamalek)
    move
    assert_response :ok
    assert_equal "cancelled", empty.reload.status

    { "booked" => "private", "pending_payment" => "private", nil => "group" }.each_with_index do |(status, kind), i|
      at = @new + (i + 2).days
      taken = session(at, kind: kind, coach: @sara, capacity: 3)
      book(taken, status: status) if status
      move at: at
      assert_equal [ 409, "coach busy" ], [ response.status, error ], "#{kind} #{status}"
      check at: at
      assert_response :conflict
    end
  end

  test "giving a session away uses up the new coach's empty private time, also from another branch" do
    @lina.coach_branches.destroy_all
    CoachBranch.create!(gym_user: @lina, branch: @zamalek)
    empty = session(@start, coach: @lina, branch: @zamalek)
    booking = book
    get "/provider/sessions/#{@slot.id}/coaches", headers: auth(@owner)
    lina = data["coaches"].find { _1["id"] == @lina.id }
    assert_equal [ true, "Zamalek" ], lina.values_at("free", "branchName")
    post "/provider/sessions/#{@slot.id}/coach", params: { coachId: @lina.id }, headers: auth(@owner), as: :json
    assert_response :ok
    assert_equal [ { "id" => booking.id, "name" => "Nour", "moved" => true } ], data["clients"]
    assert_equal [ "cancelled", @lina.id, @branch.id ], [ empty.reload.status, @slot.reload.coach_id, @slot.branch_id ]
  end

  test "busy asks about another coach too" do
    session(@new, kind: "group", coach: @lina, capacity: 5)
    get "/provider/sessions/#{@slot.id}/busy", headers: auth(@owner)
    assert_empty data["busy"]
    get "/provider/sessions/#{@slot.id}/busy?coachId=#{@lina.id}", headers: auth(@owner)
    assert_equal [ @new.iso8601 ], data["busy"].map { _1["startsAt"] }
  end

  test "both ways of changing a session hold the new coach's calendar first" do
    sent = trips do
      move coachId: @lina.id
      post "/provider/sessions/#{@slot.id}/coach", params: { coachId: @sara.id }, headers: auth(@owner), as: :json
    end
    seen = sent.filter_map { _1[/pg_advisory_xact_lock\(hashtext\('#{@academy.id}:([^']+)'/, 1] }
    assert_response :ok
    assert_equal [ @lina.id, @sara.id ], seen
  end

  # ---------------------------------------------------------------- who

  test "only the owner can look or move; a gym keeps its own rules" do
    check
    assert_response :ok
    get "/provider/sessions/#{@slot.id}/move_check", params: { startsAt: @new.iso8601 }, headers: auth(@sara)
    assert_response :forbidden
    @academy.update!(kind: "gym")
    give_sports(@academy)
    sub = make_sub(make_client, ends_at: Time.utc(2030, 12, 2))
    booking = book(client: sub.client, sub: sub)
    move at: 2.hours.from_now
    assert_response :ok
    assert_equal "booked", booking.reload.status
  end
end
