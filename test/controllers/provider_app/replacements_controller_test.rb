require "test_helper"
require "support/give_session"
require_relative "../../support/replacement_fixtures"

# GET /provider/replacements and POST /provider/replacements/:id/{accept,decline,withdraw}
class ProviderApp::ReplacementsControllerTest < ActionDispatch::IntegrationTest
  include ChangesSessions

  include ReplacementFixtures

  setup do
    build_academy
    @client = make_client
    @package = make_sub(@client)
    @payment = pay(@package)
  end

  def data = response.parsed_body["data"]
  def error = response.parsed_body["error"]

  def answer(req, action, user = @owner)
    post "/provider/replacements/#{req.id}/#{action}", headers: auth(user), as: :json
  end

  test "coach accepts a client request: new slot and booking on the same subscription, held payment used" do
    req = make_request(client: @client, sub: @package, coach: @sara)
    original = req.booking.slot

    assert_difference -> { SessionSlot.count } => 1, -> { Booking.count } => 1 do
      answer req, "accept", @sara
    end

    assert_response :ok
    assert_equal "accepted", data["status"]
    req.reload
    assert_equal "accepted", req.status
    assert_equal "staff", req.decided_by_type
    assert_equal @sara.id, req.decided_by_id
    booking = Booking.find(req.new_booking_id)
    assert_equal "booked", booking.status
    assert_equal @package.id, booking.subscription_id
    assert_equal @client.id, booking.client_id
    slot = booking.slot
    assert_equal data["slot"]["slotId"], slot.id
    assert_equal [ "private", 1, 1, "open", nil, @sara.id, "women", @branch.id ],
                 [ slot.kind, slot.capacity, slot.booked_count, slot.status, slot.rule_id, slot.coach_id, slot.audience, slot.branch_id ]
    assert_equal [ req.starts_at, req.ends_at ], [ slot.starts_at, slot.ends_at ]
    assert_equal 3, @package.reload.sessions_used
    assert_nil @payment.reload.refund_needed_at
    assert_equal "open", original.reload.status # not overlapping the new time: left alone

    assert_equal [ { "v" => 1, "type" => "replacement.accepted.client", "channels" => %w[in_app push], "to" => { "type" => "client", "id" => @client.id },
                     "refs" => { "requestId" => req.id }, "facts" => { "clock" => "rails" } } ], asked
    assert_empty staff_pushes
  end

  test "an academy coach cannot answer another coach's request (404)" do
    req = make_request(client: @client, sub: @package, coach: @sara)
    assert_no_difference -> { SessionSlot.count } do
      answer req, "accept", @lina
    end
    assert_response :not_found
    answer req, "decline", @lina
    assert_response :not_found
    assert_equal "pending", req.reload.status
  end

  test "a coach-less (owner) request is answered by the owner, not by a coach" do
    req = make_request(client: @client, sub: @package)
    answer req, "accept", @sara
    assert_response :not_found
    answer req, "accept", @owner
    assert_response :ok
  end

  test "the owner can answer any coach's request" do
    req = make_request(client: @client, sub: @package, coach: @lina)
    answer req, "decline", @owner
    assert_response :ok
    assert_equal "declined", data["status"]
  end

  test "another provider's request is 404" do
    req = make_request(client: @client, sub: @package)
    other = give_sports(Provider.create!(name: "Other", kind: "academy", status: "approved"), "swimming")
    boss = GymUser.create!(provider: other, name: "Boss", phone: "+201012370777", password_hash: HASH, is_owner: true, status: "active")
    answer req, "accept", boss
    assert_response :not_found
  end

  test "decline settles a client early package: a session returns, no extension, ended comes back to active" do
    ends = 2.days.from_now.change(usec: 0)
    @package.update!(status: "ended", sessions_used: 8, ends_at: ends)
    req = make_request(client: @client, sub: @package, early: true)

    answer req, "decline"
    assert_response :ok
    assert_equal "declined", data["status"]
    @package.reload
    assert_equal 7, @package.sessions_used
    assert_equal ends.to_i, @package.ends_at.to_i
    assert_equal "active", @package.status
    assert_equal "declined", req.reload.status
    note = client_notes(@client, "replacement.declined.client").sole
    assert_equal({ "clock" => "rails", "oldStartsAt" => req.booking.slot.starts_at.utc.iso8601(3) }, note["facts"])

    # a second tap answers 200 again and settles nothing more
    assert_no_difference [ -> { Notification.count }, -> { OutboxMessage.count } ] do
      answer req, "decline"
    end
    assert_response :ok
    assert_equal 7, @package.reload.sessions_used
  end

  test "decline floors a package at zero" do
    pkg = make_sub(@client, used: 0)
    req = make_request(client: @client, sub: pkg)
    answer req, "decline"
    assert_equal 0, pkg.reload.sessions_used
  end

  test "decline of an early single session flags the payment once; late cancel flags nothing" do
    single = make_sub(@client, package: false)
    paid = pay(single)
    req = make_request(client: @client, sub: single, early: true)
    answer req, "decline"
    assert_not_nil paid.reload.refund_needed_at
    flagged = paid.refund_needed_at
    answer req, "decline"
    assert_equal flagged, paid.reload.refund_needed_at

    late_sub = make_sub(@client, package: false)
    late_paid = pay(late_sub)
    late = make_request(client: @client, sub: late_sub, early: false)
    answer late, "decline"
    assert_response :ok
    assert_nil late_paid.reload.refund_needed_at
    late_pkg = make_sub(@client, used: 4)
    late2 = make_request(client: @client, sub: late_pkg, early: false)
    answer late2, "decline"
    assert_equal 4, late_pkg.reload.sessions_used
  end

  test "decline when the admin already refunded the single payment does not flag again" do
    single = make_sub(@client, package: false)
    paid = pay(single, provider_ref: "tx-1")
    admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    PaymentRefund.create!(payment: paid, amount_piastres: 25_000, reason: "Session cancelled", admin_user: admin)
    req = make_request(client: @client, sub: single)
    answer req, "decline"
    assert_nil paid.reload.refund_needed_at
  end

  test "accept at or past the proposed start (or under an hour before) becomes expired: 409, settled once, both sides told" do
    req = make_request(client: @client, sub: @package, coach: @sara, new_start: 30.minutes.from_now.change(usec: 0))

    assert_no_difference -> { SessionSlot.count } do
      answer req, "accept", @sara
    end
    assert_response :conflict
    assert_equal "expired", error
    assert_equal "expired", req.reload.status
    assert_equal 2, @package.reload.sessions_used # early package: one session returned
    assert_equal 1, client_notes(@client, "replacement.expired.client").count
    assert_equal 1, staff_pushes.size
    assert_equal [ "replacement.expired.staff", { "type" => "provider", "id" => @sara.id }, { "requestId" => req.id }, @sara.id ],
                 staff_pushes.first.values_at("type", "to", "refs").push(staff_pushes.first.dig("facts", "coachId"))

    assert_no_difference [ -> { Notification.count }, -> { OutboxMessage.count } ] do
      answer req, "accept", @sara
    end
    assert_response :conflict
    assert_equal "expired", error
    assert_equal 2, @package.reload.sessions_used
  end

  test "accept after the package ends is 409 and the request stays pending" do
    pkg = make_sub(@client, ends_at: 4.days.from_now)
    req = make_request(client: @client, sub: pkg, new_start: 6.days.from_now.change(usec: 0))
    assert_no_difference -> { SessionSlot.count } do
      answer req, "accept"
    end
    assert_response :conflict
    assert_equal "after package ends", error
    assert_equal "pending", req.reload.status
    assert_equal 3, pkg.reload.sessions_used
  end

  test "a clash with the coach's other session is 409 coach busy and the request stays pending" do
    req = make_request(client: @client, sub: @package, coach: @sara)
    SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @branch, coach_id: @sara.id, kind: "private", starts_at: req.starts_at + 30.minutes,
                        ends_at: req.starts_at + 90.minutes, capacity: 1)
    assert_no_difference -> { Booking.count } do
      answer req, "accept", @sara
    end
    assert_response :conflict
    assert_equal "coach busy", error
    assert_equal "pending", req.reload.status
  end

  # A4: the owner's own sessions carry the owner's id at an academy.
  test "the owner's own slots clash with the owner's other sessions" do
    req = make_request(client: @client, sub: @package, coach: @owner)
    SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @branch, coach_id: @owner.id, kind: "group", starts_at: req.starts_at,
                        ends_at: req.starts_at + 1.hour, capacity: 5)
    answer req, "accept"
    assert_response :conflict
    assert_equal "coach busy", error
  end

  test "the cancelled session's own slot clashes only when someone else booked it, otherwise it is closed" do
    start = 3.days.from_now.change(usec: 0)
    req = make_request(client: @client, sub: @package, orig_start: start, new_start: start + 30.minutes)
    original = req.booking.slot
    original.update!(booked_count: 1)
    answer req, "accept"
    assert_response :conflict
    assert_equal "coach busy", error

    original.update!(booked_count: 0)
    answer req, "accept"
    assert_response :ok
    assert_equal "cancelled", original.reload.status
    assert_not_nil original.cancelled_at
    assert_equal "accepted", req.reload.status
  end

  test "double accept makes one session and one notification" do
    req = make_request(client: @client, sub: @package)
    answer req, "accept"
    assert_response :ok
    first = data["slot"]["slotId"]
    assert_no_difference [ -> { SessionSlot.count }, -> { Notification.count } ] do
      answer req, "accept"
    end
    assert_response :ok
    assert_equal first, data["slot"]["slotId"]
  end

  test "a different answer after the request is final is 409 not pending" do
    req = make_request(client: @client, sub: @package)
    answer req, "decline"
    answer req, "accept"
    assert_response :conflict
    assert_equal "not pending", error
  end

  test "owner withdraws their own staff proposal: staff settlement (+7 days), client told; accept or decline of it is 403" do
    pkg = make_sub(@client, used: 3, ends_at: 2.days.from_now.change(usec: 0))
    req = make_request(client: @client, sub: pkg, by: "staff", coach: @sara)
    answer req, "accept", @sara
    assert_response :forbidden
    answer req, "decline", @sara
    assert_response :forbidden

    answer req, "withdraw", @sara
    assert_response :ok
    assert_equal "withdrawn", data["status"]
    pkg.reload
    assert_equal 2, pkg.sessions_used
    assert_operator pkg.ends_at, :>=, 6.days.from_now
    assert_equal "withdrawn", req.reload.status
    note = client_notes(@client, "replacement.withdrawn.client").sole
    assert_equal({ "type" => "package", "left" => 6, "total" => 8 }, note.dig("facts", "outcome"))

    assert_no_difference [ -> { Notification.count }, -> { OutboxMessage.count } ] do
      answer req, "withdraw", @sara
    end
    assert_response :ok
    assert_equal 2, pkg.reload.sessions_used
  end

  test "only the staff member who proposed, or the owner, can withdraw a staff request" do
    req = make_request(client: @client, sub: @package, by: "staff", coach: @sara)
    req.update!(requested_by_id: @owner.id) # the owner cancelled Sara's session and proposed the time
    answer req, "withdraw", @sara
    assert_response :forbidden
    assert_equal "pending", req.reload.status
    answer req, "withdraw", @lina
    assert_response :not_found
    answer req, "withdraw", @owner
    assert_response :ok
  end

  test "list: canWithdraw is true only for the requester or the owner" do
    req = make_request(client: @client, sub: @package, by: "staff", coach: @sara)
    req.update!(requested_by_id: @owner.id) # the owner proposed on Sara's session
    get "/provider/replacements", headers: auth(@sara)
    assert_equal [ false ], data["requests"].map { _1["canWithdraw"] }
    get "/provider/replacements", headers: auth(@owner)
    assert_equal [ true ], data["requests"].map { _1["canWithdraw"] }
    req.update!(requested_by_id: @sara.id)
    get "/provider/replacements", headers: auth(@sara)
    assert_equal [ true ], data["requests"].map { _1["canWithdraw"] }
  end

  test "withdrawing a client's request is 403" do
    req = make_request(client: @client, sub: @package)
    answer req, "withdraw"
    assert_response :forbidden
    assert_equal "pending", req.reload.status
  end

  test "list: shape, pending first, last 7 days of resolved only, coach sees only their own" do
    mine = make_request(client: @client, sub: @package, coach: @sara, orig_start: 3.days.from_now.change(usec: 0))
    other_client = make_client("Mona Hassan")
    theirs = make_request(client: other_client, sub: make_sub(other_client), coach: @lina)
    old = make_request(client: other_client, sub: make_sub(other_client), status: "declined")
    old.update!(decided_at: 9.days.ago)
    recent = make_request(client: other_client, sub: make_sub(other_client), status: "accepted", coach: @sara)
    recent.update!(decided_at: 1.day.ago)

    get "/provider/replacements", headers: auth(@sara)
    assert_response :ok
    rows = data["requests"]
    assert_equal [ mine.id, recent.id ], rows.map { _1["id"] }
    first = rows.first
    assert_equal({ "id" => mine.id, "status" => "pending", "clientName" => "Nour Ali", "clientId" => @client.id, "childName" => nil,
                   "oldStartsAt" => mine.booking.slot.starts_at.iso8601, "startsAt" => mine.starts_at.iso8601,
                   "endsAt" => mine.ends_at.iso8601, "note" => nil, "requestedBy" => "client", "canAnswer" => true,
                   "kind" => "cancelled", "answerBy" => (mine.starts_at - 1.hour).iso8601,
                   "canWithdraw" => false, "mine" => false, "link" => { "kind" => "package", "left" => 5, "total" => 8 } }, first)

    get "/provider/replacements", headers: auth(@owner)
    ids = data["requests"].map { _1["id"] }
    assert_equal [ mine.id, theirs.id, recent.id ].sort, ids.sort
    assert_equal "pending", data["requests"].first["status"]
    assert_not_includes ids, old.id
  end

  test "list: a staff request can be withdrawn not answered; a lapsed pending one reads expired; single link" do
    single = make_sub(@client, package: false)
    staff = make_request(client: @client, sub: single, by: "staff", note: "Pool is free")
    lapsed = make_request(client: @client, sub: @package, new_start: 20.minutes.from_now.change(usec: 0))
    get "/provider/replacements", headers: auth(@owner)
    rows = data["requests"].index_by { _1["id"] }
    assert_equal [ false, true, "staff", "Pool is free", { "kind" => "single", "left" => nil, "total" => nil } ],
                 rows[staff.id].values_at("canAnswer", "canWithdraw", "requestedBy", "note", "link")
    assert_equal [ "expired", false, false ], rows[lapsed.id].values_at("status", "canAnswer", "canWithdraw")
    assert_equal staff.id, data["requests"].first["id"] # live pending before the lapsed one
  end

  test "a weekly-schedule edit keeps a slot a client cancelled from, so its request still lists and resolves" do
    rule = AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @branch, kind: "private", weekday: 1, start_time: "09:00",
                                    end_time: "10:00", published: true)
    req = make_request(client: @client, sub: @package, coach: @sara)
    slot = req.booking.slot
    slot.update!(rule_id: rule.id)
    empty = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @branch, rule_id: rule.id, kind: "private", starts_at: 4.days.from_now,
                                ends_at: 4.days.from_now + 1.hour, capacity: 1, booked_count: 0, status: "open", audience: "women")

    ProviderApp::SlotGenerator.purge_future_open(rule)
    ProviderApp::SlotGenerator.purge_future_open(rule, keep_moved: true)

    assert SessionSlot.exists?(slot.id)
    assert_not SessionSlot.exists?(empty.id)
    get "/provider/replacements", headers: auth(@owner)
    assert_response :ok
    assert_includes data["requests"].map { _1["id"] }, req.id
    answer req, "decline"
    assert_response :ok
  end

  test "removing a coach keeps the slot a client cancelled from" do
    req = make_request(client: @client, sub: @package, coach: @sara)
    ProviderApp::AcademyCoaches.remove!(@academy, @sara)
    assert SessionSlot.exists?(req.booking.slot_id)
    get "/provider/replacements", headers: auth(@owner)
    assert_response :ok
  end

  test "accept is 409 subscription not active when the subscription is cancelled, payment_failed or pending; request stays pending" do
    %w[cancelled payment_failed checkout_open pending_payment].each do |status|
      sub = make_sub(make_client("C #{status}"), status: status)
      req = make_request(client: sub.client, sub: sub, coach: @sara)
      assert_no_difference -> { SessionSlot.count } do
        answer req, "accept", @sara
      end
      assert_response :conflict, status
      assert_equal "subscription not active", error, status
      assert_equal "pending", req.reload.status, status
    end
  end

  test "list: mine is true only for the viewing gym user's own staff request" do
    staff = make_request(client: @client, sub: @package, by: "staff", coach: @sara)
    staff.update!(requested_by_id: @sara.id)
    client_req = make_request(client: make_client("Other"), sub: make_sub(@client), coach: @sara)
    get "/provider/replacements", headers: auth(@sara)
    rows = data["requests"].index_by { _1["id"] }
    assert_equal true, rows[staff.id]["mine"]
    assert_equal false, rows[client_req.id]["mine"]
    get "/provider/replacements", headers: auth(@owner)
    assert_equal false, data["requests"].find { _1["id"] == staff.id }["mine"]
  end

  test "a withdrawn staff proposal tells the client the settlement outcome and sends the cancelled email (package)" do
    pkg = make_sub(@client, used: 3, total: 8)
    req = make_request(client: @client, sub: pkg, by: "staff", coach: @sara)
    req.booking.slot.update!(cancel_reason: "Coach is sick")
    answer req, "withdraw", @sara
    assert_response :ok
    # The words ("The session stays cancelled. The session is back in your package: 6 of 8 left.", the email) are the Node
    # catalog's: src/notify/catalog/replacements.test.ts.
    given = { "type" => "package", "left" => 6, "total" => 8 }
    old = req.booking.slot.starts_at.utc.iso8601(3)
    assert_equal [ [ "replacement.withdrawn.client", %w[in_app push], { "clock" => "rails", "oldStartsAt" => old, "outcome" => given } ],
                   [ "replacement.session_cancelled.client", %w[email], { "clock" => "rails", "oldStartsAt" => old, "reason" => "Coach is sick", "outcome" => given } ] ],
                 client_notes(@client).map { _1.values_at("type", "channels", "facts") }
    assert_equal 0, OutboxMessage.where(kind: %w[email push]).count
  end

  test "a lapsed staff proposal on a single session tells the client about the refund" do
    single = make_sub(@client, package: false)
    pay(single, amount_piastres: 25_000)
    req = make_request(client: @client, sub: single, by: "staff", coach: @sara)
    ProviderApp::Replacement.resolve!(req, "expired", actor: nil)
    refund = { "type" => "refund", "amountPiastres" => 25_000 }
    assert_equal [ [ "replacement.expired.client", refund ], [ "replacement.session_cancelled.client", refund ] ],
                 client_notes(@client).map { [ _1["type"], _1.dig("facts", "outcome") ] }
  end

  test "a client request that lapses sends no outcome sentence and no email" do
    req = make_request(client: @client, sub: @package, coach: @sara)
    ProviderApp::Replacement.resolve!(req, "expired", actor: nil)
    assert_nil client_notes(@client, "replacement.expired.client").sole.dig("facts", "outcome")
    assert_empty client_notes(@client, "replacement.session_cancelled.client")
  end

  # --- a client asks to move a session they keep (cancel_kind "move") ---

  def make_move(coach: @sara, sub: @package, **times)
    req = make_request(client: @client, sub: sub, coach: coach, **times)
    req.booking.update!(status: "booked", cancelled_by: nil, cancelled_at: nil)
    req.booking.slot.update!(booked_count: 1)
    req.update!(cancel_kind: "move")
    req
  end

  def open_slot(req, branch: @branch, **attrs)
    SessionSlot.create!({ sport_id: sport_id("swimming"), provider: @academy, branch: branch, coach_id: @sara.id, kind: "private", starts_at: req.starts_at, ends_at: req.ends_at,
                          capacity: 1, booked_count: 0, status: "open", audience: "women" }.merge(attrs))
  end

  test "move accepted: the booking goes to the coach's open slot, the old one opens again, nothing is used or paid" do
    req = make_move
    zamalek = Branch.create!(provider: @academy, name: "Zamalek", status: "active")
    target = open_slot(req, branch: zamalek)
    assert_no_difference -> { SessionSlot.count } do
      answer req, "accept", @sara
    end
    assert_response :ok
    moved = Booking.find(req.reload.new_booking_id)
    assert_equal [ target.id, "booked", @package.id ], [ moved.slot_id, moved.status, moved.subscription_id ]
    assert_equal 1, target.reload.booked_count
    old = req.booking.reload
    assert_equal [ "cancelled", "client", 0, "open" ], [ old.status, old.cancelled_by, old.slot.booked_count, old.slot.status ]
    assert_equal 3, @package.reload.sessions_used
    assert_nil @payment.reload.refund_needed_at
    # The words name the new session's branch (Zamalek): the catalog reads it from the new booking when it sends.
    assert_equal [ "replacement.accepted.client" ], client_notes(@client).map { _1["type"] }
  end

  test "move accepted when the open slot is gone: a one-off session; also over the old time" do
    start = 3.days.from_now.change(usec: 0)
    req = make_move(orig_start: start, new_start: start + 30.minutes)
    assert_difference -> { SessionSlot.count } => 1 do
      answer req, "accept", @sara
    end
    assert_response :ok
    assert_equal "cancelled", req.booking.slot.reload.status # empty and overlapping: closed
    assert_equal req.starts_at, Booking.find(req.reload.new_booking_id).slot.starts_at
  end

  test "move to a time somebody else took is 409 and leaves everything as it was" do
    req = make_move
    open_slot(req, booked_count: 1)
    answer req, "accept", @sara
    assert_response :conflict
    assert_equal "coach busy", error
    assert_equal [ "pending", "booked", 1 ], [ req.reload.status, req.booking.reload.status, req.booking.slot.reload.booked_count ]
  end

  test "move declined: still booked, no session back, no refund, and the client is told so" do
    single = make_sub(@client, package: false)
    payment = pay(single)
    [ [ make_move, @package ], [ make_move(sub: single, orig_start: 4.days.from_now.change(usec: 0)), single ] ].each do |req, sub|
      used = sub.reload.sessions_used
      answer req, "decline", @sara
      assert_response :ok
      assert_equal "booked", req.booking.reload.status
      assert_equal used, sub.reload.sessions_used
    end
    assert_nil payment.reload.refund_needed_at
    # "Your session stays on <its time>": the old time is a fact; the catalog words a move so.
    assert_equal [ "move" ] * 2, SessionReplacementRequest.where(id: client_notes(@client, "replacement.declined.client").map { _1.dig("refs", "requestId") }).pluck(:cancel_kind)
    assert client_notes(@client, "replacement.declined.client").all? { _1.dig("facts", "oldStartsAt").present? }
  end

  test "move under an hour before the current session, or with that session gone, can't be accepted" do
    soon = make_move(orig_start: 50.minutes.from_now.change(usec: 0))
    gone = make_move(orig_start: 4.days.from_now.change(usec: 0))
    gone.booking.slot.update!(status: "cancelled")
    get "/provider/replacements", headers: auth(@sara)
    assert_equal [ [ "move", "expired", false ] ] * 2, data["requests"].map { _1.values_at("kind", "status", "canAnswer") }

    [ soon, gone ].each do |req|
      answer req, "accept", @sara
      assert_response :conflict
      assert_equal [ "expired", "booked" ], [ req.reload.status, req.booking.reload.status ]
    end
    assert_equal 1, client_notes(@client).count # only about the one whose session is still on
  end

  test "the coach cancels or moves the session themself: the request closes without its own message" do
    cancelled = make_move
    moved = make_move(orig_start: 4.days.from_now.change(usec: 0))
    cancel_session(@academy, cancelled.booking.slot, by: AdminUser.create!(email: "admin@coachna.app", name: "Admin", password: "Secret123"), leaving: true)
    move_session(@academy, moved.booking.slot, by: @owner, at: 8.days.from_now.iso8601)
    assert_equal %w[declined declined], [ cancelled.reload.status, moved.reload.status ]
    assert_empty client_notes(@client, "replacement.declined.client")
    assert_equal "booked", moved.booking.reload.status
  end

  test "signed-out is 401" do
    get "/provider/replacements"
    assert_response :unauthorized
  end

  test "accepting another time for a single session moves the end of its purchase with it" do
    single = make_sub(@client, package: false)
    single.update!(ends_at: 1.day.from_now)
    req = make_request(client: @client, sub: single, coach: @sara)
    single.update!(status: "ended")
    ends = @package.reload.ends_at
    answer req, "accept"
    assert_response :ok
    assert_equal [ req.ends_at, "active" ], [ single.reload.ends_at, single.status ]
    assert_equal ends, @package.reload.ends_at
  end
end
