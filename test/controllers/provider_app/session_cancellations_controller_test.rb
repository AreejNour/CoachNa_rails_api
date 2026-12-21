require "test_helper"

# POST /provider/sessions/:slot_id/cancel
class ProviderApp::SessionCancellationsControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @academy = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @branch = Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201012370099", password_hash: HASH,
                             is_owner: true, status: "active")
    @sara = GymUser.create!(provider: @academy, name: "Sara", phone: "+201012370001", password_hash: HASH, status: "active")
    @headers = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
    @seq = 0
    @slot = slot_at(Time.utc(2030, 12, 15, 15, 0))
  end

  def data = response.parsed_body["data"]

  def slot_at(at, provider: @academy, branch: @branch, kind: "private")
    SessionSlot.create!(provider: provider, branch: branch, kind: kind, starts_at: at, ends_at: at + 1.hour, capacity: 3)
  end

  def book(slot, name:, email: nil)
    @seq += 1
    client = Client.create!(phone: format("+2010888%05d", @seq), password_hash: HASH, full_name: name, email: email)
    Booking.create!(client: client, slot: slot, provider: slot.provider, subscription_id: SecureRandom.uuid, party_size: 1, status: "booked")
    client
  end

  # "Reassign sessions": what is left of a coach who is leaving, the only cancel with clients in the session.
  def cancel_leaving(slot = @slot, headers: @headers, **body)
    slot.update!(coach_id: @sara.id) if slot.coach_id.nil?
    post "/provider/sessions/#{slot.id}/cancel_leaving", params: body, headers: headers, as: :json
  end

  def cancel(slot = @slot, headers: @headers, **body)
    post "/provider/sessions/#{slot.id}/cancel", params: body, headers: headers, as: :json
  end

  test "with clients in it a new time is required, from any app version" do
    book(@slot, name: "Nour Ali")
    [ {}, { proposal: { startsAt: 3.days.from_now.iso8601 } } ].each do |body|
      assert_no_difference([ -> { Notification.where(recipient_type: "client").count }, -> { OutboxMessage.count } ]) { cancel(**body) }
      assert_response :unprocessable_entity
      assert_equal "new time required", response.parsed_body["error"]
    end
    @slot.bookings.update_all(status: "pending_payment")
    cancel
    assert_response :unprocessable_entity, "someone paying counts too"
    assert_equal "open", @slot.reload.status
  end

  test "a leaving coach's session is cancelled with no new time, by the academy owner only and never their own" do
    book(@slot, name: "Nour Ali")
    post "/provider/sessions/#{@slot.id}/cancel_leaving", headers: @headers, as: :json
    assert_equal [ 422, "not a leaving coach" ], [ response.status, response.parsed_body["error"] ], "the owner's own session"
    cancel_leaving headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@sara.id)}" }
    assert_response :forbidden
    cancel_leaving
    assert_response :ok
    assert_equal [ "cancelled", true ], [ @slot.reload.status, @slot.cancelled_coach_leaving ]
  end

  test "owner cancels: columns set, notification + push per client, email only with an address" do
    @sara.update!(status: "removed") # gets no push of their own
    with_mail = book(@slot, name: "Nour Ali", email: "nour@example.com")
    no_mail = book(@slot, name: "Layla Hassan")

    assert_difference [ -> { Notification.where(recipient_type: "client").count }, -> { OutboxMessage.where(kind: "push").count } ], 2 do
      assert_difference -> { OutboxMessage.where(kind: "email").count }, 1 do
        cancel_leaving reason: "  Pool maintenance  "
      end
    end

    assert_response :ok
    assert_equal 2, data["notified"]
    assert_equal "cancelled", data["session"]["status"]
    assert_equal "Pool maintenance", data["session"]["cancelReason"]
    assert_not_nil data["session"]["cancelledAt"]
    @slot.reload
    assert_equal "cancelled", @slot.status
    assert_equal "Pool maintenance", @slot.cancel_reason
    assert_equal @owner.id, @slot.cancelled_by
    assert_equal %w[booked booked], @slot.bookings.map(&:status)

    notes = Notification.where(type: "session_cancelled")
    assert_equal [ no_mail.id, with_mail.id ].sort, notes.map(&:recipient_id).sort
    note = notes.find_by(recipient_id: with_mail.id)
    assert_equal "تم إلغاء الحصة", note.title
    assert_equal "Session cancelled", note.title_en
    assert_equal "training_bookings", note.data["screen"]
    assert_includes note.body_en, "Pool maintenance"
    assert_includes note.body_en, "Sun 15 Dec, 5:00 PM"
    assert_includes note.body, "الأحد ١٥ ديسمبر، ٥:٠٠ م"

    email = OutboxMessage.where(kind: "email").last.payload
    assert_equal "nour@example.com", email["to"]
    assert_equal "session_cancelled", email["template"]
    assert_equal "Nour", email["firstName"]
    assert_equal({ "kind" => "private", "whenAr" => "الأحد ١٥ ديسمبر، ٥:٠٠ م", "whenEn" => "Sun 15 Dec, 5:00 PM",
                   "branchName" => "Main", "providerName" => "Swim Academy", "reason" => "Pool maintenance" }, email["data"])
  end

  test "zero booked clients: cancels and notifies nobody" do
    assert_no_difference [ -> { Notification.where(recipient_type: "client").count }, -> { OutboxMessage.count } ] do
      cancel
    end
    assert_response :ok
    assert_equal 0, data["notified"]
    assert_equal "cancelled", @slot.reload.status
    assert_nil @slot.cancel_reason
  end

  test "academy coach gets 403 and the slot stays open" do
    @slot.update!(coach_id: @sara.id)
    cancel headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@sara.id)}" }
    assert_response :forbidden
    assert_equal "open", @slot.reload.status
  end

  test "another provider's slot is 404" do
    other = give_sports(Provider.create!(name: "Other", kind: "academy", status: "approved"), "swimming")
    theirs = slot_at(Time.utc(2030, 12, 15, 15, 0), provider: other, branch: Branch.create!(provider: other, name: "O", status: "active"))
    cancel theirs
    assert_response :not_found
    assert_equal "open", theirs.reload.status
  end

  test "a started session is 409" do
    started = slot_at(1.hour.ago)
    book(started, name: "Nour Ali")
    assert_no_difference -> { Notification.where(recipient_type: "client").count } do
      cancel started
    end
    assert_response :conflict
    assert_equal "open", started.reload.status
  end

  test "cancelling twice is 409 with no new notifications" do
    book(@slot, name: "Nour Ali", email: "nour@example.com")
    cancel_leaving
    assert_response :ok

    assert_no_difference [ -> { Notification.where(recipient_type: "client").count }, -> { OutboxMessage.count } ] do
      cancel_leaving
    end
    assert_response :conflict
  end

  test "reason over 300 characters is 400; exactly 300 is fine" do
    cancel reason: "x" * 301
    assert_response :bad_request
    assert_equal "open", @slot.reload.status

    cancel reason: "x" * 300
    assert_response :ok
  end

  test "the sessions list carries cancelledAt and cancelReason" do
    book(@slot, name: "Nour Ali")
    cancel_leaving reason: "Sick coach"

    get "/provider/sessions?days=60", headers: @headers, as: :json
    # Slot is in 2030, outside the window; check the open one's nil fields instead via the cancel response.
    assert_response :ok
    soon = slot_at(2.days.from_now)
    book(soon, name: "Omar Said")
    get "/provider/sessions", headers: @headers, as: :json
    item = response.parsed_body["data"]["sessions"].find { _1["slotId"] == soon.id }
    assert_nil item["cancelledAt"]
    assert_nil item["cancelReason"]

    cancel_leaving soon, reason: "Sick coach"
    get "/provider/sessions", headers: @headers, as: :json
    item = response.parsed_body["data"]["sessions"].find { _1["slotId"] == soon.id }
    assert_equal "Sick coach", item["cancelReason"]
    assert_not_nil item["cancelledAt"]
  end

  test "the slot's coach is pushed (and it is kept for their list), unless they are the acting user or the owner's NULL slot" do
    coached = slot_at(Time.utc(2030, 12, 16, 15, 0))
    coached.update!(coach_id: @sara.id)
    assert_no_difference -> { Notification.where(recipient_type: "client").count } do
      assert_difference -> { OutboxMessage.where(kind: "push").count }, 1 do
        cancel coached
      end
    end
    push = OutboxMessage.where(kind: "push").last.payload
    assert_equal [ "session_cancelled" ], Notification.where(recipient_type: "provider", recipient_id: @sara.id).pluck(:type)
    assert_equal({ "type" => "provider", "id" => @sara.id }, push["recipient"])
    assert_equal({ "ar" => "تم إلغاء الحصة", "en" => "Session cancelled" }, push["title"])
    assert_equal({ "screen" => "provider_sessions", "slotId" => coached.id, "coachId" => @sara.id }, push["data"])


    assert_no_difference -> { OutboxMessage.where(kind: "push").count } do
      cancel @slot # NULL coach = the acting owner
    end
  end

  test "an owner-coached (NULL) slot cancelled by the owner pushes nobody" do
    assert_no_difference -> { OutboxMessage.where(kind: "push").count } do
      cancel
    end
  end
end
