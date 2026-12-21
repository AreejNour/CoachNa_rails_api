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
    GymUser.create!(provider: @academy, name: name, phone: phone, password_hash: HASH, status: "active")
  end

  def slot_at(at, provider: @academy, branch: @branch, kind: "private", coach: nil, rule: nil, minutes: 60)
    SessionSlot.create!(provider: provider, branch: branch, kind: kind, starts_at: at, ends_at: at + minutes.minutes,
                        capacity: 3, coach_id: coach&.id, rule: rule)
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

  def provider_pushes
    OutboxMessage.where(kind: "push").select { _1.payload.dig("recipient", "type") == "provider" }
  end

  test "owner changes the coach: columns set, client push + in-app + email, pushes to new and old coach" do
    with_mail = book(@slot, email: "nour@example.com")
    pending = book(@slot, name: "Layla Hassan", status: "pending_payment")
    lapsed = book(@slot, name: "Omar Said", email: "omar@example.com", status: "cancelled")

    assert_difference -> { Notification.where(recipient_type: "client").count }, 2 do
      assert_difference -> { OutboxMessage.where(kind: "push").count }, 4 do
        assert_difference -> { OutboxMessage.where(kind: "email").count }, 1 do
          change note: "  Sara is unwell  "
        end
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

    notes = Notification.where(type: "session_coach_changed")
    assert_equal [ pending.id, with_mail.id ].sort, notes.map(&:recipient_id).sort
    assert_not_includes notes.map(&:recipient_id), lapsed.id
    note = notes.find_by(recipient_id: with_mail.id)
    assert_equal "مدرب جديد لحصتك", note.title
    assert_equal "New coach for your session", note.title_en
    assert_equal "training_bookings", note.data["screen"]
    assert_equal "Your private session on Sun 15 Dec, 5:00 PM at Main is now with Omar (was Sara). Note: Sara is unwell", note.body_en
    assert_includes note.body, "حصتك الخاصة يوم الأحد ١٥ ديسمبر، ٥:٠٠ م في Main أصبحت مع Omar بدلًا من Sara."
    assert_includes note.body, "ملاحظة: Sara is unwell"

    email = OutboxMessage.where(kind: "email").last.payload
    assert_equal "nour@example.com", email["to"]
    assert_equal "session_coach_changed", email["template"]
    assert_equal "Nour", email["firstName"]
    assert_equal({ "kind" => "private", "whenAr" => "الأحد ١٥ ديسمبر، ٥:٠٠ م", "whenEn" => "Sun 15 Dec, 5:00 PM",
                   "branchName" => "Main", "providerName" => "Swim Academy", "newCoachName" => "Omar",
                   "oldCoachName" => "Sara", "note" => "Sara is unwell" }, email["data"])

    pushes = provider_pushes
    assert_equal [ @omar.id, @sara.id ].sort, pushes.map { _1.payload["recipient"]["id"] }.sort
    new_push = pushes.find { _1.payload["recipient"]["id"] == @omar.id }.payload
    assert_equal({ "ar" => "تم إسناد حصة إليك", "en" => "Session assigned to you" }, new_push["title"])
    assert_equal({ "screen" => "provider_sessions", "slotId" => @slot.id, "coachId" => @omar.id }, new_push["data"])
    assert_equal "Private · Sun 15 Dec, 5:00 PM · Main", new_push["body"]["en"]
    old_push = pushes.find { _1.payload["recipient"]["id"] == @sara.id }.payload
    assert_equal({ "ar" => "تم نقل حصتك لمدرب آخر", "en" => "Session moved to another coach" }, old_push["title"])
    assert_equal "Private · Sun 15 Dec, 5:00 PM · Main · now with Omar", old_push["body"]["en"]
    assert_equal({ "screen" => "provider_sessions", "slotId" => @slot.id, "coachId" => @sara.id }, old_push["data"])
  end

  test "owner hands their own session to a coach: no push to the owner, only the coach; owner's id stored as NULL" do
    mine = slot_at(@start + 1.day)
    change mine, to: @sara
    assert_response :ok
    assert_equal @sara.id, mine.reload.coach_id
    assert_equal "Owner", mine.coach_changed_from_name
    assert_equal [ @sara.id ], provider_pushes.map { _1.payload["recipient"]["id"] }

    OutboxMessage.delete_all
    change mine, to: @owner
    assert_response :ok
    assert_nil mine.reload.coach_id
    assert_equal "Sara", mine.coach_changed_from_name
    assert_equal [ @sara.id ], provider_pushes.map { _1.payload["recipient"]["id"] }
  end

  test "posting the current coach (or the owner for a NULL slot) is invalid" do
    change @slot, to: @sara
    assert_response :bad_request
    assert_equal "invalid coach", response.parsed_body["error"]
    mine = slot_at(@start + 1.day)
    change mine, to: @owner
    assert_response :bad_request
  end

  test "candidates: every coach here except the current one; busy filled; free first, then this branch; other branches named" do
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
    assert_equal [ "Owner", "Elsewhere", "Omar" ], list.map { _1["name"] }
    assert_equal [ @owner.id, elsewhere.id, @omar.id ], list.map { _1["id"] }
    assert_equal [ true, true, false ], list.map { _1["free"] }
    assert_equal [ nil, "Zamalek", nil ], list.map { _1["branchName"] }
    assert_nil list[0]["busy"]
    assert_equal({ "startsAt" => (@start + 30.minutes).iso8601, "branchName" => "Zamalek" }, list[2]["busy"])
  end

  test "owner is listed only when they coach; owner busy via NULL slots" do
    slot_at(@start + 10.minutes, branch: @other_branch, kind: "group")
    candidates
    assert_equal [ false ], data["coaches"].select { _1["id"] == @owner.id }.map { _1["free"] }
    @owner.update!(coaches: false)
    candidates
    assert_not_includes data["coaches"].map { _1["id"] }, @owner.id
  end

  test "candidates exclude the owner when the owner is the current coach" do
    mine = slot_at(@start + 1.day)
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

  test "busy for the owner counts NULL-coach slots" do
    slot_at(@start + 30.minutes, kind: "group")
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
                                    start_time: "17:00", end_time: "18:00", published: true)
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
                                    start_time: "17:00", end_time: "18:00", published: true)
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
    give_sports(@academy, "football")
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
end
