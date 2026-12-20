require "test_helper"
require "support/trips"

# GET /provider/sessions/:slot_id/busy and POST /provider/sessions/:slot_id/reschedule
class ProviderApp::SessionReschedulesControllerTest < ActionDispatch::IntegrationTest
  include Trips

  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    travel_to Time.utc(2030, 12, 1, 10, 0)
    @academy = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved", sports: %w[swimming])
    @branch = Branch.create!(provider: @academy, name: "Main", status: "active")
    @other_branch = Branch.create!(provider: @academy, name: "Zamalek", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201012370099", password_hash: HASH,
                             is_owner: true, status: "active")
    @sara = GymUser.create!(provider: @academy, name: "Sara", phone: "+201012370001", password_hash: HASH, status: "active")
    @headers = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
    @seq = 0
    @slot = slot_at(Time.utc(2030, 12, 15, 15, 0))
    @new_start = Time.utc(2030, 12, 16, 16, 0)
  end

  teardown { travel_back }

  def data = response.parsed_body["data"]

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

  def reschedule(slot = @slot, at: @new_start, headers: @headers, **body)
    post "/provider/sessions/#{slot.id}/reschedule", params: { startsAt: at.respond_to?(:iso8601) ? at.iso8601 : at }.merge(body),
                                                     headers: headers, as: :json
  end

  def busy(slot = @slot, headers: @headers)
    get "/provider/sessions/#{slot.id}/busy", headers: headers, as: :json
  end

  def make_rule
    AvailabilityRule.create!(provider: @academy, branch: @branch, kind: "private", weekday: 0, start_time: "17:00",
                             end_time: "18:00", published: true)
  end

  test "a move clears clients' coming answers and reminder marks" do
    book(@slot)
    Booking.where(slot_id: @slot.id).update_all(coming: "yes", coming_answered_at: Time.current, confirm_reminded_at: Time.current)
    reschedule
    assert_response :success
    b = Booking.find_by!(slot_id: @slot.id)
    assert_nil b.coming
    assert_nil b.coming_answered_at
    assert_nil b.confirm_reminded_at
  end

  test "owner moves: times shifted, columns set, push per booked and pending client, email only with an address" do
    with_mail = book(@slot, email: "nour@example.com")
    pending = book(@slot, name: "Layla Hassan", status: "pending_payment")
    lapsed = book(@slot, name: "Omar Said", email: "omar@example.com", status: "cancelled")

    assert_difference [ -> { Notification.where(recipient_type: "client").count }, -> { OutboxMessage.where(kind: "push").count } ], 2 do
      assert_difference -> { OutboxMessage.where(kind: "email").count }, 1 do
        reschedule note: "  Pool is closed  "
      end
    end

    assert_response :ok
    assert_equal 2, data["notified"]
    assert_equal @new_start.iso8601, data["session"]["startsAt"]
    assert_equal (@new_start + 1.hour).iso8601, data["session"]["endsAt"]
    assert_equal Time.utc(2030, 12, 15, 15, 0).iso8601, data["session"]["rescheduledFrom"]
    assert_equal "Pool is closed", data["session"]["rescheduleNote"]
    @slot.reload
    assert_equal @new_start, @slot.starts_at
    assert_equal @new_start + 1.hour, @slot.ends_at
    assert_equal Time.utc(2030, 12, 15, 15, 0), @slot.rescheduled_from
    assert_equal Time.current, @slot.rescheduled_at
    assert_equal @owner.id, @slot.rescheduled_by
    assert_equal "Pool is closed", @slot.reschedule_note
    assert_nil @slot.rule_starts_at
    assert_equal "open", @slot.status

    notes = Notification.where(type: "session_rescheduled")
    assert_equal [ pending.id, with_mail.id ].sort, notes.map(&:recipient_id).sort
    assert_not_includes notes.map(&:recipient_id), lapsed.id
    note = notes.find_by(recipient_id: with_mail.id)
    assert_equal "تم تغيير موعد الحصة", note.title
    assert_equal "Session time changed", note.title_en
    assert_equal "training_bookings", note.data["screen"]
    assert_equal "Your private session at Main with Swim Academy moved from Sun 15 Dec, 5:00 PM to Mon 16 Dec, 6:00 PM. " \
                 "Note: Pool is closed", note.body_en
    assert_includes note.body, "من الأحد ١٥ ديسمبر، ٥:٠٠ م إلى الاثنين ١٦ ديسمبر، ٦:٠٠ م"
    assert_includes note.body, "ملاحظة: Pool is closed"

    email = OutboxMessage.where(kind: "email").last.payload
    assert_equal "nour@example.com", email["to"]
    assert_equal "session_rescheduled", email["template"]
    assert_equal "Nour", email["firstName"]
    assert_equal({ "kind" => "private", "branchName" => "Main", "providerName" => "Swim Academy",
                   "oldWhenAr" => "الأحد ١٥ ديسمبر، ٥:٠٠ م", "oldWhenEn" => "Sun 15 Dec, 5:00 PM",
                   "newWhenAr" => "الاثنين ١٦ ديسمبر، ٦:٠٠ م", "newWhenEn" => "Mon 16 Dec, 6:00 PM",
                   "note" => "Pool is closed" }, email["data"])
  end

  test "a rule slot records rule_starts_at once; a second move keeps it and rescheduled_from is the first move's time" do
    rule = make_rule
    rule_slot = slot_at(Time.utc(2030, 12, 15, 15, 0), rule: rule)
    reschedule rule_slot
    assert_response :ok
    rule_slot.reload
    assert_equal Time.utc(2030, 12, 15, 15, 0), rule_slot.rule_starts_at

    second = Time.utc(2030, 12, 17, 12, 0)
    reschedule rule_slot, at: second
    assert_response :ok
    rule_slot.reload
    assert_equal Time.utc(2030, 12, 15, 15, 0), rule_slot.rule_starts_at
    assert_equal @new_start, rule_slot.rescheduled_from
    assert_equal second, rule_slot.starts_at
  end

  test "the weekly generator does not recreate a moved slot's old time, also after a second move" do
    zone = ProviderApp::ScheduleTime::ZONE
    rule = make_rule
    old_start = zone.local(2030, 12, 8, 17, 0, 0) # a Sunday, rule time in Cairo
    rule_slot = slot_at(old_start, rule: rule)
    reschedule rule_slot, at: old_start + 2.days
    assert_response :ok
    ProviderApp::SlotGenerator.materialize_rule(rule.reload, weeks_ahead: 2)
    assert_not rule.session_slots.where(starts_at: old_start).where.not(id: rule_slot.id).exists?
    assert_equal 0, rule.session_slots.where(starts_at: old_start).count

    reschedule rule_slot, at: old_start + 4.days
    assert_response :ok
    ProviderApp::SlotGenerator.materialize_rule(rule.reload, weeks_ahead: 2)
    assert_equal 0, rule.session_slots.where(starts_at: old_start).count
    assert_equal 1, rule.session_slots.where(id: rule_slot.id).count
  end

  test "coach busy: overlap at another branch is 409 with the conflict" do
    slot_at(@new_start + 30.minutes, branch: @other_branch, kind: "group")
    assert_no_difference -> { Notification.where(recipient_type: "client").count } do
      reschedule
    end
    assert_response :conflict
    body = response.parsed_body
    assert_equal "coach busy", body["error"]
    assert_equal({ "startsAt" => (@new_start + 30.minutes).iso8601, "branchName" => "Zamalek" }, body["conflict"])
    assert_equal Time.utc(2030, 12, 15, 15, 0), @slot.reload.starts_at
  end

  test "touching ends are fine and the slot's own time is never busy" do
    slot_at(@new_start + 1.hour, branch: @other_branch)
    slot_at(@new_start - 1.hour, branch: @other_branch)
    reschedule
    assert_response :ok
  end

  test "moving to a time that overlaps its own current time is fine" do
    @slot.reload
    reschedule at: @slot.starts_at + 30.minutes # overlaps only its own current time
    assert_response :ok
  end

  test "the owner's NULL-coach slots count as the owner's; another coach's do not" do
    slot_at(@new_start, coach: @sara, branch: @other_branch, kind: "group")
    reschedule
    assert_response :ok # Sara is busy, the owner is not

    owner_slot = slot_at(Time.utc(2030, 12, 20, 9, 0), coach: @owner, kind: "group")
    theirs = slot_at(Time.utc(2030, 12, 21, 9, 0), branch: @other_branch, kind: "group")
    reschedule theirs, at: Time.utc(2030, 12, 20, 9, 30)
    assert_response :conflict, "a NULL-coach slot and an owner-id slot are the same person"
    reschedule owner_slot, at: Time.utc(2030, 12, 21, 9, 30)
    assert_response :conflict
  end

  test "a cancelled slot does not make the coach busy" do
    gone = slot_at(@new_start)
    gone.update!(status: "cancelled")
    reschedule
    assert_response :ok
  end

  test "a session can take next week's empty time of its own weekly rule, and the week isn't made again" do
    rule = make_rule
    a = slot_at(Time.utc(2030, 12, 15, 15, 0), rule: rule)
    b = slot_at(Time.utc(2030, 12, 22, 15, 0), rule: rule)
    reschedule a, at: b.starts_at
    assert_response :ok
    assert_equal [ "cancelled", nil ], [ b.reload.status, b.rule_id ]
    ProviderApp::SlotGenerator.materialize_rule(rule)
    assert_equal [ a.id ], rule.session_slots.open.where(starts_at: [ Time.utc(2030, 12, 15, 15, 0), Time.utc(2030, 12, 22, 15, 0) ]).pluck(:id)
  end

  test "invalid times are 400" do
    reschedule at: 30.minutes.from_now
    assert_response :bad_request
    assert_equal "invalid time", response.parsed_body["error"]
    reschedule at: 31.days.from_now
    assert_response :bad_request
    reschedule at: @slot.starts_at
    assert_response :bad_request
    reschedule at: "not a time"
    assert_response :bad_request
    reschedule at: "2030-12-16T18:00:00"
    assert_response :bad_request
    assert_equal "invalid time", response.parsed_body["error"]
    reschedule at: nil
    assert_response :bad_request
    assert_equal Time.utc(2030, 12, 15, 15, 0), @slot.reload.starts_at

    reschedule at: 61.minutes.from_now
    assert_response :ok
  end

  test "note over 300 characters is 400; exactly 300 is fine" do
    reschedule note: "x" * 301
    assert_response :bad_request
    assert_equal "note too long", response.parsed_body["error"]
    reschedule note: "x" * 300
    assert_response :ok
  end

  test "academy coach gets 403; another provider's slot is 404" do
    @slot.update!(coach_id: @sara.id)
    sara = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@sara.id)}" }
    reschedule headers: sara
    assert_response :forbidden
    busy headers: sara
    assert_response :forbidden

    other = Provider.create!(name: "Other", kind: "academy", status: "approved", sports: %w[swimming])
    theirs = slot_at(Time.utc(2030, 12, 15, 15, 0), provider: other, branch: Branch.create!(provider: other, name: "O", status: "active"))
    reschedule theirs
    assert_response :not_found
    busy theirs
    assert_response :not_found
  end

  test "a started or cancelled session is 409 with no notifications" do
    started = slot_at(1.hour.ago)
    book(started)
    cancelled = slot_at(Time.utc(2030, 12, 18, 9, 0))
    book(cancelled)
    cancelled.update!(status: "cancelled")
    assert_no_difference [ -> { Notification.where(recipient_type: "client").count }, -> { OutboxMessage.count } ] do
      reschedule started
      assert_response :conflict
      assert_equal "session already started", response.parsed_body["error"]
      reschedule cancelled
      assert_response :conflict
      assert_equal "session not open", response.parsed_body["error"]
    end
  end

  test "busy lists the coach's groups and booked private sessions in the next 30 days, not empty private times" do
    inside = slot_at(Time.utc(2030, 12, 10, 9, 0), branch: @other_branch, kind: "group")
    later = slot_at(Time.utc(2030, 12, 20, 9, 0), coach: @owner)
    later.update!(booked_count: 1)
    slot_at(Time.utc(2030, 12, 11, 9, 0)) # nobody booked: free
    slot_at(Time.utc(2030, 12, 12, 9, 0), kind: "group").update!(status: "cancelled")
    slot_at(Time.utc(2030, 12, 13, 9, 0), coach: @sara, kind: "group")
    slot_at(Time.utc(2031, 2, 1, 9, 0), kind: "group")
    slot_at(Time.utc(2030, 11, 30, 9, 0), kind: "group")
    busy
    assert_response :ok
    assert_equal [ { "startsAt" => inside.starts_at.iso8601, "endsAt" => inside.ends_at.iso8601, "branchName" => "Zamalek" },
                   { "startsAt" => later.starts_at.iso8601, "endsAt" => later.ends_at.iso8601, "branchName" => "Main" } ], data["busy"]
  end

  def moved_empty_rule_slot
    rule = make_rule
    old_start = ProviderApp::ScheduleTime::ZONE.local(2030, 12, 8, 17, 0, 0)
    moved = slot_at(old_start, rule: rule)
    reschedule moved, at: old_start + 2.days
    assert_response :ok
    [ rule.reload, moved, old_start ]
  end

  test "editing the rule keeps an empty moved slot and does not bring the old time back" do
    rule, moved, old_start = moved_empty_rule_slot
    ProviderApp::ScheduleRules.update!(@academy, rule, rule.attributes.symbolize_keys.slice(:branch_id, :coach_id, :kind, :weekday,
                                       :start_time, :end_time, :audience).merge(capacity: 5, published: true))
    assert_equal old_start + 2.days, moved.reload.starts_at
    assert_equal 0, rule.session_slots.where(starts_at: old_start).count
  end

  test "ScheduleRebuild keeps an empty moved slot" do
    rule, moved, old_start = moved_empty_rule_slot
    ProviderApp::ScheduleRebuild.call(io: StringIO.new)
    assert_equal old_start + 2.days, moved.reload.starts_at
    assert_equal 0, rule.session_slots.where(starts_at: old_start).count
  end

  test "unpublishing the rule purges an empty moved slot" do
    rule, moved, = moved_empty_rule_slot
    ProviderApp::ScheduleRules.set_published!(@academy, rule, false)
    assert_not SessionSlot.exists?(moved.id)
  end

  test "ScheduleRebuild leaves a moved slot's capacity alone" do
    rule = make_rule
    moved = slot_at(Time.utc(2030, 12, 15, 15, 0), rule: rule)
    book(moved)
    moved.update!(booked_count: 1)
    reschedule moved, at: Time.utc(2030, 12, 16, 16, 0)
    assert_response :ok
    ProviderApp::ScheduleRebuild.call(io: StringIO.new)
    assert_equal 3, moved.reload.capacity
  end

  test "the slot's coach is pushed on a move, not when they are the actor" do
    coached = slot_at(Time.utc(2030, 12, 17, 15, 0), coach: @sara)
    assert_no_difference -> { Notification.where(recipient_type: "client").count } do
      assert_difference -> { OutboxMessage.where(kind: "push").count }, 1 do
        reschedule coached, at: Time.utc(2030, 12, 18, 15, 0)
      end
    end
    push = OutboxMessage.where(kind: "push").last.payload
    assert_equal({ "type" => "provider", "id" => @sara.id }, push["recipient"])
    assert_equal({ "ar" => "تم تغيير موعد الحصة", "en" => "Session time changed" }, push["title"])
    assert_equal({ "screen" => "provider_sessions", "slotId" => coached.id, "coachId" => @sara.id }, push["data"])

    assert_no_difference -> { OutboxMessage.where(kind: "push").count } do
      reschedule @slot # NULL coach = the acting owner
    end
  end

  test "a single session's purchase ends with the session at its new time, a package's end stays" do
    nour = book(@slot)
    layla = book(@slot, name: "Layla")
    pkg = ProviderPackage.create!(provider: @academy, name: "Pack", duration_days: 30, price_piastres: 80_000, session_count: 8, booking_type: "private")
    until_then = @slot.ends_at + 20.days
    single, package = [ [ nour, nil, @slot.ends_at ], [ layla, pkg.id, until_then ] ].map do |client, package_id, ends_at|
      Subscription.create!(client: client, partner_type: "training", provider_id: @academy.id, provider_package_id: package_id, status: "active", price_piastres: 1,
                           commission_percent: 10, commission_piastres: 0, starts_at: Time.current, ends_at: ends_at, sessions_total: 1, sessions_used: 1)
        .tap { |sub| Booking.where(client_id: client.id).update_all(subscription_id: sub.id) }
    end
    reschedule
    assert_response :ok
    assert_equal [ @new_start + 1.hour, until_then ], [ single.reload.ends_at, package.reload.ends_at ]
  end
end
