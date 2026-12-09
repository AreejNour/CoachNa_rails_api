require "test_helper"

class CoachApp::SupportControllerTest < ActionDispatch::IntegrationTest
  JPEG = "\xFF\xD8\xFF\xE0fakejpegbytes".b
  PNG = "\x89PNG\r\n\x1A\nfakepng".b
  WEBP = "RIFF\x10\x00\x00\x00WEBPVP8 ".b

  setup do
    @coach = Coach.create!(phone: "+201012348001", password_hash: "h", full_name: "Coach Mona")
    @other = Coach.create!(phone: "+201012348002", password_hash: "h", full_name: "Coach Other")
    @client = Client.create!(phone: "+201012348101", password_hash: "h", full_name: "Cl")
    @sub = make_sub(@coach, @client)
  end

  teardown { FileUtils.rm_rf(Rails.root.join("tmp/test-storage/support")) }

  def make_sub(coach, client, status: "active")
    pkg = coach.coach_packages.create!(name: "P", price_piastres: 1000, duration_days: 30, includes: [ "x" ])
    Subscription.create!(client_id: client.id, coach_id: coach.id, package_id: pkg.id, status: status,
                         price_piastres: 1000, commission_percent: 10, commission_piastres: 100,
                         starts_at: 1.day.ago, ends_at: 30.days.from_now)
  end

  def auth(coach = @coach) = { "Authorization" => "Bearer #{CoachApp::AccessToken.sign(coach.id)}" }
  def data = response.parsed_body["data"]

  def upload(bytes: JPEG, type: "image/jpeg", name: "a.jpg")
    Rack::Test::UploadedFile.new(StringIO.new(bytes), type, true, original_filename: name)
  end

  def open_ticket(coach = @coach, **extra)
    post "/coach/support/tickets", params: { topic: "app", subject: "App crashes", body: "It crashes on open" }.merge(extra),
                                   headers: auth(coach)
    assert_response :created
    SupportTicket.find(data["ticket"]["id"])
  end

  test "every route needs a token" do
    get "/coach/support/tickets"
    assert_response :unauthorized
    post "/coach/support/tickets", params: { topic: "app", subject: "Hello", body: "x" }
    assert_response :unauthorized
  end

  # ── create ───────────────────────────────────────────────────────────────────

  test "create returns 201 with the detail shape and an open ticket" do
    post "/coach/support/tickets", params: { topic: "subscription", subject: "  Where is my client  ",
                                             body: "  Help please ", subscriptionId: @sub.id }, headers: auth
    assert_response :created
    ticket = data["ticket"]
    assert_equal %w[closedAt createdAt id paymentId status subject subscriptionId topic], ticket.keys.sort
    assert_equal "open", ticket["status"]
    assert_equal "Where is my client", ticket["subject"]
    assert_equal @sub.id, ticket["subscriptionId"]
    assert_nil ticket["paymentId"]
    assert_equal 1, data["messages"].size
    msg = data["messages"][0]
    assert_equal %w[authorType body createdAt id photoUrls], msg.keys.sort
    assert_equal "coach", msg["authorType"]
    assert_equal "Help please", msg["body"]
    assert_equal [], msg["photoUrls"]

    row = SupportTicket.find(ticket["id"])
    assert_equal [ "coach", @coach.id ], [ row.opener_type, row.opener_id ]
  end

  test "create stores photos[] under support/<ticket>/ and allows no body with a photo" do
    post "/coach/support/tickets",
         params: { topic: "app", subject: "Screenshot", photos: [ upload, upload(bytes: WEBP, type: "image/webp", name: "b.webp") ] },
         headers: auth
    assert_response :created
    ticket_id = data["ticket"]["id"]
    msg = data["messages"][0]
    assert_nil msg["body"]
    assert_equal [ "/coach/support/tickets/#{ticket_id}/messages/#{msg['id']}/photos/0",
                   "/coach/support/tickets/#{ticket_id}/messages/#{msg['id']}/photos/1" ], msg["photoUrls"]
    keys = SupportMessage.find(msg["id"]).photo_keys
    assert_match %r{\Asupport/#{ticket_id}/[0-9a-f-]{36}\.jpg\z}, keys[0]
    assert_match %r{\Asupport/#{ticket_id}/[0-9a-f-]{36}\.webp\z}, keys[1]

    get msg["photoUrls"][1], headers: auth
    assert_response :ok
    assert_equal "image/webp", response.media_type
    assert_equal WEBP, response.body.b
  end

  test "create validates topic, subject, body-or-photo, photo count and type" do
    bad = [
      { topic: "refund", subject: "Hello", body: "x" },
      { topic: "app", subject: "Hi", body: "x" },
      { topic: "app", subject: "a" * 121, body: "x" },
      { topic: "app", subject: "Hello" },
      { topic: "app", subject: "Hello", body: "   " },
      { topic: "app", subject: "Hello", body: "a" * 4001 },
      { topic: "app", subject: "Hello", photos: Array.new(4) { upload } },
      { topic: "app", subject: "Hello", photos: [ upload(bytes: "GIF89a".b, type: "image/gif", name: "a.gif") ] },
      { topic: "app", subject: "Hello", photos: [ upload(bytes: PNG, type: "image/jpeg") ] }
    ]
    bad.each do |params|
      post "/coach/support/tickets", params: params, headers: auth
      assert_response :bad_request, params.inspect
    end
    assert_equal 0, SupportTicket.count
  end

  test "a subscription that is not one of the coach's clients' is 422" do
    other_client = Client.create!(phone: "+201012348102", password_hash: "h", full_name: "OC")
    foreign = make_sub(@other, other_client)
    third_client = Client.create!(phone: "+201012348103", password_hash: "h", full_name: "TC")
    unpaid = make_sub(@coach, third_client, status: "checkout_open")

    [ foreign.id, unpaid.id, SecureRandom.uuid ].each do |id|
      post "/coach/support/tickets", params: { topic: "app", subject: "Hello", body: "x", subscriptionId: id }, headers: auth
      assert_response :unprocessable_entity, id
    end
    post "/coach/support/tickets", params: { topic: "app", subject: "Hello", body: "x", subscriptionId: "not-a-uuid" },
                                   headers: auth
    assert_response :bad_request
    assert_equal 0, SupportTicket.count
  end

  test "a coach cannot link a payment (422)" do
    payment_id = SecureRandom.uuid
    post "/coach/support/tickets", params: { topic: "payment", subject: "Hello", body: "x", paymentId: payment_id },
                                   headers: auth
    assert_response :unprocessable_entity
    assert_equal 0, SupportTicket.count
  end

  # ── list ─────────────────────────────────────────────────────────────────────

  test "list returns the coach's tickets newest activity first with preview and unread, not others'" do
    older = open_ticket
    newer = open_ticket
    open_ticket(@other)
    older.update!(last_activity_at: 2.hours.ago)
    newer.update!(last_activity_at: 1.hour.ago)
    newer.messages.create!(author_type: "admin", author_id: SecureRandom.uuid, body: "We are on it", created_at: 1.minute.from_now)

    get "/coach/support/tickets", headers: auth
    assert_response :ok
    rows = data["tickets"]
    assert_equal [ newer.id, older.id ], rows.map { |r| r["id"] }
    assert_equal %w[id lastActivityAt lastMessagePreview status subject topic unreadFromSupport], rows[0].keys.sort
    assert_equal "We are on it", rows[0]["lastMessagePreview"]
    assert_equal true, rows[0]["unreadFromSupport"]
    assert_equal false, rows[1]["unreadFromSupport"]

    travel 2.minutes do
      get "/coach/support/tickets/#{newer.id}", headers: auth
      get "/coach/support/tickets", headers: auth
    end
    assert_equal false, data["tickets"][0]["unreadFromSupport"]
    assert newer.reload.opener_last_read_at
  end

  # ── someone else's ticket (Review Focus 1) ──────────────────────────────────

  test "another coach's ticket is 404 for read, reply, close and photo" do
    ticket = open_ticket
    msg = ticket.messages.first

    get "/coach/support/tickets/#{ticket.id}", headers: auth(@other)
    assert_response :not_found
    post "/coach/support/tickets/#{ticket.id}/messages", params: { body: "sneaky" }, headers: auth(@other)
    assert_response :not_found
    post "/coach/support/tickets/#{ticket.id}/close", headers: auth(@other)
    assert_response :not_found
    get "/coach/support/tickets/#{ticket.id}/messages/#{msg.id}/photos/0", headers: auth(@other)
    assert_response :not_found
    assert_equal 1, ticket.messages.count
    assert_equal "open", ticket.reload.status
  end

  test "a patient's ticket is not reachable by a coach with the same id space" do
    ticket = SupportTicket.create!(opener_type: "client", opener_id: @coach.id, topic: "app", subject: "Patient one")
    get "/coach/support/tickets/#{ticket.id}", headers: auth
    assert_response :not_found
  end

  # ── reply, close, reopen (Review Focus 2) ───────────────────────────────────

  test "reply adds a message, sets open and bumps last_activity_at" do
    ticket = open_ticket
    ticket.update!(status: "answered", last_activity_at: 1.day.ago)

    post "/coach/support/tickets/#{ticket.id}/messages", params: { body: "Thanks", photos: [ upload ] }, headers: auth
    assert_response :created
    assert_equal "open", data["ticket"]["status"]
    last = data["messages"].last
    assert_equal [ "coach", "Thanks", 1 ], [ last["authorType"], last["body"], last["photoUrls"].size ]
    assert_equal 2, data["messages"].size
    ticket.reload
    assert_equal "open", ticket.status
    assert_operator ticket.last_activity_at, :>, 1.minute.ago
  end

  test "close sets closed and closed_at; a reply on a closed ticket reopens it" do
    ticket = open_ticket
    ticket.update!(last_activity_at: 1.day.ago)
    activity = ticket.reload.last_activity_at
    post "/coach/support/tickets/#{ticket.id}/close", headers: auth
    assert_response :ok
    assert_equal "closed", data["ticket"]["status"]
    assert data["ticket"]["closedAt"]
    assert_equal 1, data["messages"].size
    ticket.reload
    assert_equal "closed", ticket.status
    assert ticket.closed_at
    assert_equal activity, ticket.last_activity_at

    post "/coach/support/tickets/#{ticket.id}/messages", params: { body: "Still broken" }, headers: auth
    assert_response :created
    ticket.reload
    assert_equal "open", ticket.status
    assert_nil ticket.closed_at
  end

  test "a coach reply on a resolved ticket reopens it and clears resolved_at" do
    ticket = open_ticket
    ticket.update!(status: "resolved", resolved_at: 1.day.ago)
    post "/coach/support/tickets/#{ticket.id}/messages", params: { body: "Not fixed" }, headers: auth
    assert_response :created
    ticket.reload
    assert_equal "open", ticket.status
    assert_nil ticket.resolved_at
  end

  test "reply needs a body or a photo" do
    ticket = open_ticket
    post "/coach/support/tickets/#{ticket.id}/messages", params: { body: "" }, headers: auth
    assert_response :bad_request
    assert_equal 1, ticket.messages.count
  end

  # ── photos (Review Focus 5) ──────────────────────────────────────────────────

  test "a photo index out of range or a message from another ticket is 404" do
    with_photo = SupportTicket.find(post_photo_ticket)
    other = open_ticket
    msg = with_photo.messages.first

    get "/coach/support/tickets/#{with_photo.id}/messages/#{msg.id}/photos/1", headers: auth
    assert_response :not_found
    get "/coach/support/tickets/#{other.id}/messages/#{msg.id}/photos/0", headers: auth
    assert_response :not_found
    get "/coach/support/tickets/#{with_photo.id}/messages/#{msg.id}/photos/0", headers: auth
    assert_response :ok
    assert_equal "image/jpeg", response.media_type
  end

  def post_photo_ticket
    post "/coach/support/tickets", params: { topic: "app", subject: "Photo", photos: [ upload ] }, headers: auth
    data["ticket"]["id"]
  end
end
