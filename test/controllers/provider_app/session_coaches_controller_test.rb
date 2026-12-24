require "test_helper"
require "support/trips"
require "support/admin_weekly_time_change"

# GET /provider/sessions/:slot_id/coaches, POST /provider/sessions/:slot_id/coach, and the removal guard
class ProviderApp::SessionCoachesControllerTest < ActionDispatch::IntegrationTest
  include Trips
  include AdminWeeklyTimeChange

  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    travel_to Time.utc(2030, 12, 1, 10, 0)
    @academy = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @branch = Branch.create!(provider: @academy, name: "Main", status: "active")
    @other_branch = Branch.create!(provider: @academy, name: "Zamalek", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201012370099", password_hash: HASH,
                             is_owner: true, status: "active", coaches: true)
    give_sports(@owner, "swimming")
    @sara = member("Sara", "+201012370001")
    @omar = member("Omar", "+201012370002")
    [ @owner, @sara, @omar ].each { CoachBranch.create!(gym_user: _1, branch: @branch) }
    @headers = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
    @seq = 0
    @start = Time.utc(2030, 12, 15, 15, 0)
    @slot = slot_at(@start, coach: @sara)
  end

  teardown { travel_back }

  def data = response.parsed_body["data"]

  def member(name, phone)
    give_sports(GymUser.create!(provider: @academy, name: name, phone: phone, password_hash: HASH, status: "active"), "swimming")
  end

  def slot_at(at, provider: @academy, branch: @branch, kind: "private", coach: nil, rule: nil, minutes: 60)
    SessionSlot.create!(provider: provider, branch: branch, kind: kind, starts_at: at, ends_at: at + minutes.minutes,
                        capacity: 3, coach_id: coach&.id, rule: rule, sport_id: Sport.find_by!(key: "swimming").id)
  end

  def book(slot, name: "Nour Ali", email: nil, status: "booked")
    @seq += 1
    client = Client.create!(phone: format("+2010888%05d", @seq), password_hash: HASH, full_name: name, email: email)
    Booking.create!(client: client, slot: slot, provider: slot.provider, subscription_id: SecureRandom.uuid, party_size: 1, status: status)
    client
  end

  def candidates(slot = @slot, headers: @headers)
    get "/provider/sessions/#{slot.id}/coaches", headers: headers, as: :json
  end

  def change(slot = @slot, to: @omar, headers: @headers, **body)
    post "/provider/sessions/#{slot.id}/coach", params: { coachId: to.id }.merge(body), headers: headers, as: :json
  end

  # The notification requests written (Notify.row); Node words and sends them (src/notify/catalog/sessions.ts).
  def requests = OutboxMessage.where(kind: "notify").order(:created_at).map(&:payload)
  def told(type) = requests.select { _1.dig("to", "type") == type }
  def staff_told = told("provider").map { _1.dig("to", "id") }

  test "owner changes the coach: columns set, each booked or paying client told once, the new and the old coach told" do
    with_mail = book(@slot, email: "nour@example.com")
    pending = book(@slot, name: "Layla Hassan", status: "pending_payment")
    lapsed = book(@slot, name: "Omar Said", email: "omar@example.com", status: "cancelled")

    assert_difference -> { OutboxMessage.where(kind: "notify").count }, 4 do
      assert_no_difference -> { OutboxMessage.where.not(kind: "notify").count + Notification.count } do
        change note: "  Sara is unwell  "
      end
    end

    assert_response :ok
    assert_equal 2, data["notified"]
    assert_equal @omar.id, data["session"]["coach"]["id"]
    assert_equal "Sara", data["session"]["coachChangedFrom"]
    assert_equal "Sara is unwell", data["session"]["coachChangeNote"]
    @slot.reload
    assert_equal @omar.id, @slot.coach_id
    assert_equal Time.current, @slot.coach_changed_at
    assert_equal "Sara", @slot.coach_changed_from_name
    assert_equal "Sara is unwell", @slot.coach_change_note
    assert_equal @owner.id, @slot.coach_changed_by

    clients = told("client")
    assert_equal [ "session.coach_changed.client" ], clients.pluck("type").uniq
    assert_equal [ pending.id, with_mail.id ].sort, clients.map { _1.dig("to", "id") }.sort
    assert_not_includes clients.map { _1.dig("to", "id") }, lapsed.id
    mine = clients.find { _1.dig("to", "id") == with_mail.id }
    assert_equal %w[in_app push email], mine["channels"]
    assert_equal({ "slotId" => @slot.id, "bookingId" => Booking.find_by!(client_id: with_mail.id).id }, mine["refs"])
    assert_equal({ "startsAt" => @start.utc.iso8601(3), "branchId" => @branch.id, "coachId" => @omar.id, "newCoachId" => @omar.id,
                   "oldCoachName" => "Sara", "note" => "Sara is unwell" }, mine["facts"])
    # Only a booked place is opened by a tap.
    assert_equal({ "slotId" => @slot.id }, clients.find { _1.dig("to", "id") == pending.id }["refs"])

    staff = told("provider")
    assert_equal [ [ "session.assigned.staff", @omar.id ], [ "session.unassigned.staff", @sara.id ] ], staff.map { [ _1["type"], _1.dig("to", "id") ] }
    assert_equal({ "startsAt" => @start.utc.iso8601(3), "branchId" => @branch.id, "coachId" => @omar.id }, staff.first["facts"])
    assert_equal({ "startsAt" => @start.utc.iso8601(3), "branchId" => @branch.id, "coachId" => @sara.id, "newCoachId" => @omar.id }, staff.last["facts"])
  end

  # A4: at an academy the owner's own sessions carry the owner's id; no coach means "the academy will choose".
  test "owner hands their own session to a coach: no push to the owner, only the coach; owner's id stored" do
    mine = slot_at(@start + 1.day, coach: @owner)
    change mine, to: @sara
    assert_response :ok
    assert_equal @sara.id, mine.reload.coach_id
    assert_equal "Owner", mine.coach_changed_from_name
    assert_equal [ @sara.id ], staff_told

    OutboxMessage.delete_all
    change mine, to: @owner
    assert_response :ok
    assert_equal @owner.id, mine.reload.coach_id
    assert_equal "Sara", mine.coach_changed_from_name
    assert_equal [ @sara.id ], staff_told
  end

  test "posting the current coach (also the owner on their own session) is invalid" do
    change @slot, to: @sara
    assert_response :bad_request
    assert_equal "invalid coach", response.parsed_body["error"]
    mine = slot_at(@start + 1.day, coach: @owner)
    change mine, to: @owner
    assert_response :bad_request
  end

  test "candidates: every coach here except the current one; busy filled; this branch first (A4), free first in each; other branches named" do
    removed = member("Removed", "+201012370003")
    removed.update!(status: "removed")
    CoachBranch.create!(gym_user: removed, branch: @branch)
    elsewhere = member("Elsewhere", "+201012370004")
    CoachBranch.create!(gym_user: elsewhere, branch: @other_branch)
    slot_at(@start + 30.minutes, branch: @other_branch, coach: @omar, kind: "group")
    slot_at(@start, branch: @other_branch, coach: elsewhere) # an empty private time: free

    candidates
    assert_response :ok
    list = data["coaches"]
    assert_equal [ "Owner", "Omar", "Elsewhere" ], list.map { _1["name"] }
    assert_equal [ @owner.id, @omar.id, elsewhere.id ], list.map { _1["id"] }
    assert_equal [ true, false, true ], list.map { _1["free"] }
    assert_equal [ nil, nil, "Zamalek" ], list.map { _1["branchName"] }
    assert_nil list[0]["busy"]
    assert_equal({ "startsAt" => (@start + 30.minutes).iso8601, "branchName" => "Zamalek" }, list[1]["busy"])
  end

  test "owner is listed only when they coach; owner busy via their own sessions" do
    slot_at(@start + 10.minutes, branch: @other_branch, kind: "group", coach: @owner)
    candidates
    assert_equal [ false ], data["coaches"].select { _1["id"] == @owner.id }.map { _1["free"] }
    @owner.update!(coaches: false)
    candidates
    assert_not_includes data["coaches"].map { _1["id"] }, @owner.id
  end

  test "candidates exclude the owner when the owner is the current coach" do
    mine = slot_at(@start + 1.day, coach: @owner)
    candidates mine
    assert_equal [ "Omar", "Sara" ], data["coaches"].map { _1["name"] }
  end

  test "busy: overlap is 409 with the conflict, touching ends are fine" do
    slot_at(@start + 30.minutes, branch: @other_branch, coach: @omar, kind: "group")
    assert_no_difference -> { Notification.where(recipient_type: "client").count } do
      change
    end
    assert_response :conflict
    assert_equal "coach busy", response.parsed_body["error"]
    assert_equal({ "startsAt" => (@start + 30.minutes).iso8601, "branchName" => "Zamalek" }, response.parsed_body["conflict"])
    assert_equal @sara.id, @slot.reload.coach_id

    SessionSlot.where(coach_id: @omar.id).delete_all
    slot_at(@start + 1.hour, coach: @omar)
    slot_at(@start - 1.hour, coach: @omar)
    change
    assert_response :ok
  end

  # A4: the owner's own sessions carry the owner's id; one with no coach is on nobody's calendar.
  test "busy for the owner counts their own sessions, not those with no coach" do
    nobody = slot_at(@start + 30.minutes, kind: "group")
    change @slot, to: @owner
    assert_response :ok
    @slot.update_columns(coach_id: @sara.id)
    nobody.update_columns(coach_id: @owner.id)
    change @slot, to: @owner
    assert_response :conflict
  end

  test "non-candidate, unknown id and long note are 400" do
    stranger = GymUser.create!(provider: @academy, name: "Stranger", phone: "+201012370005", password_hash: HASH, status: "active", coaches: false)
    change @slot, to: stranger
    assert_response :bad_request
    assert_equal "invalid coach", response.parsed_body["error"]
    post "/provider/sessions/#{@slot.id}/coach", params: { coachId: SecureRandom.uuid }, headers: @headers, as: :json
    assert_response :bad_request
    change note: "x" * 301
    assert_response :bad_request
    assert_equal "note too long", response.parsed_body["error"]
  end

  test "only the academy owner: private coach provider and academy coach get 403, other provider 404" do
    private_provider = give_sports(Provider.create!(name: "Solo", kind: "private_coach", status: "approved"), "swimming")
    pb = Branch.create!(provider: private_provider, name: "B", status: "active")
    solo = GymUser.create!(provider: private_provider, name: "Solo", phone: "+201012370077", password_hash: HASH,
                           is_owner: true, status: "active")
    solo_slot = slot_at(@start, provider: private_provider, branch: pb)
    solo_headers = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(solo.id)}" }
    change solo_slot, to: solo, headers: solo_headers
    assert_response :forbidden
    candidates solo_slot, headers: solo_headers
    assert_response :forbidden

    sara_headers = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@sara.id)}" }
    change headers: sara_headers
    assert_response :forbidden
    candidates headers: sara_headers
    assert_response :forbidden

    change solo_slot
    assert_response :not_found
    candidates solo_slot
    assert_response :not_found
  end

  test "started or cancelled sessions are 409 with no notifications" do
    book(@slot)
    travel_to @start + 1.minute
    @headers = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
    assert_no_difference([ -> { Notification.where(recipient_type: "client").count }, -> { OutboxMessage.count } ]) { change }
    assert_response :conflict
    assert_equal "session already started", response.parsed_body["error"]
    travel_back
    travel_to Time.utc(2030, 12, 1, 10, 0)
    @headers = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
    @slot.update!(status: "cancelled")
    assert_no_difference([ -> { Notification.where(recipient_type: "client").count }, -> { OutboxMessage.count } ]) { change }
    assert_response :conflict
    assert_equal "session not open", response.parsed_body["error"]
  end

  test "a weekly rule edit after a change keeps the slot and its new coach" do
    zone = ProviderApp::ScheduleTime::ZONE
    rule = AvailabilityRule.create!(provider: @academy, branch: @branch, coach_id: @sara.id, kind: "private", weekday: 0,
                                    start_time: "17:00", end_time: "18:00", published: true, sport_id: sport_id("swimming"))
    at = zone.local(2030, 12, 8, 17, 0, 0)
    rs = slot_at(at, coach: @sara, rule: rule)
    change rs
    assert_response :ok

    admin_change(@academy, :update, rule, end_time: "18:30")
    assert_equal [ rs.id ], rule.session_slots.where(starts_at: at).pluck(:id)
    assert_equal @omar.id, rs.reload.coach_id
  end

  test "removal guard: booked upcoming slot is 409 with count and nothing changes; after reassigning it works" do
    book(@slot)
    book(@slot, name: "Layla", status: "pending_payment")
    second = slot_at(@start + 1.day, coach: @sara)
    book(second)
    slot_at(@start + 2.days, coach: @sara) # empty, does not count
    gone = slot_at(@start + 3.days, coach: @sara)
    book(gone, status: "cancelled") # does not count

    delete "/provider/coaches/#{@sara.id}", headers: @headers, as: :json
    assert_response :conflict
    body = response.parsed_body
    assert_equal false, body["success"]
    assert_equal "coach has booked sessions", body["error"]
    assert_equal 2, body["count"]
    assert_equal "active", @sara.reload.status
    assert SessionSlot.exists?(gone.id)

    change @slot
    change second
    delete "/provider/coaches/#{@sara.id}", headers: @headers, as: :json
    assert_response :ok
    assert_equal "removed", @sara.reload.status
  end

  test "removal keeps an empty rule slot that was handed to another coach, and removes one still the coach's" do
    rule = AvailabilityRule.create!(provider: @academy, branch: @branch, coach_id: @sara.id, kind: "private", weekday: 0,
                                    start_time: "17:00", end_time: "18:00", published: true, sport_id: sport_id("swimming"))
    handed = slot_at(@start + 1.day, coach: @sara, rule: rule)
    kept = slot_at(@start + 8.days, coach: @sara, rule: rule)
    change handed
    assert_response :ok

    delete "/provider/coaches/#{@sara.id}", headers: @headers, as: :json
    assert_response :ok
    assert SessionSlot.exists?(handed.id)
    assert_equal @omar.id, handed.reload.coach_id
    assert_not SessionSlot.exists?(kept.id)
    assert_equal false, rule.reload.published
  end

  test "20 trips at most, login and sending included, as many for a hundred clients as for one" do
    @slot.update!(capacity: 200)
    book(@slot)
    GymUser.where(provider: @academy).update_all(approval_status: "approved")
    slot_at(@start, coach: @omar) # an empty time to cancel
    one = trips { change }.size
    assert_response :ok
    99.times { |i| book(@slot, email: ("c#{i}@x.test" if i.even?)) }
    slot_at(@start, coach: @sara)
    hundred = trips { change to: @sara }.size
    assert_equal 100, data["notified"]
    assert_equal one, hundred
    assert_operator one, :<=, 20
    puts "give a session: #{one} trips" if ENV["SHOW"]
  end

  # ---- A4 Task 8: no coach yet ("the academy will choose") to a coach, or a new coach added and put on the session.

  def add_coach(slot, headers: @headers, **body)
    post "/provider/sessions/#{slot.id}/new-coach", params: { name: "Mona", gender: "female", phone: "01011112222", country: "EG" }.merge(body),
                                                    headers: headers, as: :json
  end

  def no_coach_session(at = @start + 2.days)
    slot = slot_at(at, kind: "group")
    slot.update!(booked_count: 1)
    [ slot, book(slot, email: "nour@example.com") ]
  end

  test "a session with no coach goes to a free coach of another branch; the client hears with no old coach" do
    slot, client = no_coach_session
    elsewhere = member("Elsewhere", "+201012370004")
    CoachBranch.create!(gym_user: elsewhere, branch: @other_branch)
    change slot, to: elsewhere
    assert_response :ok
    assert_equal elsewhere.id, slot.reload.coach_id
    assert_equal elsewhere.id, data["session"]["coach"]["id"]
    told = told("client").sole
    assert_equal [ "session.coach_changed.client", client.id, "" ], [ told["type"], told.dig("to", "id"), told.dig("facts", "oldCoachName") ]
  end

  test "a session with no coach: a busy coach is 409, a rejected one can't take its clients" do
    slot, = no_coach_session
    slot_at(slot.starts_at + 15.minutes, branch: @other_branch, coach: @omar, kind: "group")
    change slot, to: @omar
    assert_response :conflict
    assert_equal "coach busy", response.parsed_body["error"]
    @sara.update!(approval_status: "rejected")
    change slot, to: @sara
    assert_response :bad_request
    assert_equal "invalid coach", response.parsed_body["error"]
    assert_nil slot.reload.coach_id
  end

  test "the owner adds Mona from a session: created with its sport and branch, invited, and put on it" do
    slot, = no_coach_session
    assert_difference -> { GymUser.count }, 1 do
      add_coach slot
    end
    assert_response :ok
    mona = GymUser.find_by!(name: "Mona")
    assert_equal [ "invited", true, true, false, "female", "+201011112222" ], [ mona.status, mona.coaches, mona.app_access, mona.is_owner, mona.gender, mona.phone ]
    assert_equal [ sport_id("swimming") ], mona.sport_ids
    assert_equal [ @branch.id ], CoachBranch.where(gym_user_id: mona.id).pluck(:branch_id)
    assert_equal mona.id, slot.reload.coach_id
    assert_equal mona.id, data["session"]["coach"]["id"]
    assert_equal mona.id, data["coach"]["id"]
    assert_equal true, data["inviteSmsSent"]
    assert_equal 1, data["notified"]
    assert_equal [ mona.id ], requests.select { _1["type"] == "invite.coach" }.map { _1.dig("to", "id") }
  end

  test "adding a coach with a phone already here is 409 with their name; elsewhere, without it; nothing saved" do
    slot, = no_coach_session
    other = Provider.create!(name: "Other", kind: "academy", status: "approved")
    GymUser.create!(provider: other, name: "Hidden Name", phone: "+201011113333", password_hash: HASH, is_owner: true, status: "active")
    assert_no_difference -> { GymUser.count + OutboxMessage.count } do
      add_coach slot, phone: "01012370001"
      assert_response :conflict
      assert_equal "This phone already belongs to Sara.", response.parsed_body["error"]

      add_coach slot, phone: "01011113333"
      assert_response :conflict
      assert_equal "phone already registered", response.parsed_body["error"]
    end
    assert_nil slot.reload.coach_id
  end

  test "adding a coach needs a name, a gender and a phone" do
    slot, = no_coach_session
    assert_no_difference -> { GymUser.count } do
      [ { gender: nil }, { gender: "other" }, { name: " " }, { phone: "" }, { phone: "12" } ].each do |bad|
        add_coach slot, **bad
        assert_response :bad_request, bad.inspect
      end
    end
  end

  test "adding a coach to a session that already started saves nobody" do
    slot, = no_coach_session(Time.current - 30.minutes)
    assert_no_difference -> { GymUser.count + OutboxMessage.count } do
      add_coach slot
    end
    assert_response :conflict
    assert_equal "session already started", response.parsed_body["error"]
  end

  test "a rejected coach's two booked sessions lose the coach and are listed in Needs a coach" do
    admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    first = slot_at(@start + 3.days, coach: @sara, kind: "group")
    second = slot_at(@start + 4.days, coach: @sara, kind: "group")
    empty = slot_at(@start + 5.days, coach: @sara, kind: "group")
    [ first, second ].each { book(_1); _1.update!(booked_count: 1) }
    Admin::CoachApprovalDecision.reject!(coach: @sara, admin: admin, reason: "Wrong certificate")
    assert_equal [ nil, nil, @sara.id ], [ first, second, empty ].map { _1.reload.coach_id }
    assert_equal "Sara", first.coach_changed_from_name
    get "/provider/sessions/needs-coach", headers: @headers, as: :json
    assert_equal [ first.id, second.id ], data["sessions"].pluck("slotId")
  end
end
