require "test_helper"
require "support/trips"
require "support/crowd"

# Staff side of the training chat: /provider/chats...
class ProviderApp::ChatsControllerTest < ActionDispatch::IntegrationTest
  include Trips

  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze
  JPEG = "\xFF\xD8\xFF\xE0\x00\x10JFIF".b

  setup do
    @academy = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @branch = Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Omar Owner", phone: "+201012370001", password_hash: HASH, is_owner: true, status: "active")
    @sara = GymUser.create!(provider: @academy, name: "Sara Coach", phone: "+201012370002", password_hash: HASH, status: "active")
    @hany = GymUser.create!(provider: @academy, name: "Hany Coach", phone: "+201012370003", password_hash: HASH, status: "active")
    @seq = 0
    @nour = client("Nour Ali")
    @layla = client("Layla Hassan")
    book(@nour, @sara, at: 2.days.from_now)
    book(@layla, @hany, at: 2.days.from_now)
  end

  def client(name, status: "active")
    @seq += 1
    Client.create!(phone: format("+2010888%05d", @seq), password_hash: HASH, full_name: name, status: status)
  end

  def auth(user) = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(user.id)}" }
  def data = response.parsed_body["data"]

  def book(client, coach, at:, provider: @academy, kind: "private", status: "booked", sub: nil, slot_status: "open")
    slot = SessionSlot.create!(provider: provider, branch: @branch, coach_id: coach&.id, kind: kind, starts_at: at,
                               ends_at: at + 1.hour, capacity: 2, status: slot_status)
    Booking.create!(client: client, slot: slot, provider: provider, subscription_id: (sub || single_sub(client, provider, at)).id,
                    party_size: 1, status: status)
  end

  def single_sub(client, provider, at)
    Subscription.create!(client_id: client.id, partner_type: "training", provider_id: provider.id, provider_package_id: nil,
                         status: "active", price_piastres: 100, commission_percent: 10, commission_piastres: 10,
                         starts_at: at - 1.day, ends_at: at + 1.hour, sessions_total: 1)
  end

  def package_sub(client, left_used: 3, total: 8, status: "active", ends_at: 20.days.from_now, booking_type: "group", provider: @academy)
    pkg = ProviderPackage.create!(provider: provider, name: "8 sessions", duration_days: 30, price_piastres: 1000,
                                  session_count: total, booking_type: booking_type, party_size: 1)
    Subscription.create!(client_id: client.id, partner_type: "training", provider_id: provider.id, provider_package_id: pkg.id,
                         status: status, price_piastres: 1000, commission_percent: 10, commission_piastres: 100,
                         starts_at: 5.days.ago, ends_at: ends_at, sessions_total: total, sessions_used: left_used)
  end

  def conv_for(client, provider: @academy)
    Conversation.create!(kind: "training", client_id: client.id, provider_id: provider.id, last_message_at: Time.current)
  end

  def client_says(conv, client, text, at: Time.current)
    Message.create!(conversation_id: conv.id, sender_type: "client", sender_id: client.id, body: text, sent_at: at)
  end

  def chats = data["chats"]

  test "every route needs a token" do
    get "/provider/chats"
    assert_response :unauthorized
    post "/provider/chats/#{@nour.id}/messages", params: { body: "hi" }, as: :json
    assert_response :unauthorized
  end

  test "owner sees every client chat; academy coach sees only linked clients" do
    get "/provider/chats", headers: auth(@owner)
    assert_response :ok
    assert_equal [ "Layla Hassan", "Nour Ali" ], chats.map { _1["clientName"] }.sort

    get "/provider/chats", headers: auth(@sara)
    assert_equal [ @nour.id ], chats.map { _1["clientId"] }

    get "/provider/chats/#{@layla.id}/messages", headers: auth(@sara)
    assert_response :not_found
    post "/provider/chats/#{@layla.id}/messages", params: { body: "hi" }, headers: auth(@sara), as: :json
    assert_response :not_found
    post "/provider/chats/#{@layla.id}/read", headers: auth(@sara)
    assert_response :not_found
    assert_equal 0, Message.count
  end

  test "a coach whose linked session was cancelled no longer sees the client" do
    Booking.where(client_id: @nour.id).first.slot.update!(status: "cancelled")
    get "/provider/chats", headers: auth(@sara)
    assert_empty chats
  end

  test "the list searches by name and carries the row fields" do
    conv = conv_for(@nour)
    client_says(conv, @nour, "see you", at: 1.minute.ago)

    get "/provider/chats", params: { q: "nou" }, headers: auth(@owner)
    assert_equal 1, chats.size
    row = chats.first
    assert_equal %w[conversationId clientId clientName lastMessage lastMessageAt unread open link blocked], row.keys
    assert_equal conv.id, row["conversationId"]
    assert_equal({ "body" => "see you", "photo" => false, "fromMe" => false, "hidden" => false }, row["lastMessage"])
    assert_equal 1, row["unread"]
    assert row["open"]
    other = chats.find { _1["clientId"] == @layla.id }
    assert_nil other
  end

  test "link line for package, next session and single session" do
    pkg_client = client("Pam Package")
    package_sub(pkg_client, left_used: 3, total: 8, booking_type: "group")
    nxt = 3.days.from_now.change(usec: 0)
    book(pkg_client, nil, at: nxt, kind: "group", sub: Subscription.find_by(client_id: pkg_client.id))
    ended = client("Eve Ended")
    sub = package_sub(ended, left_used: 2, total: 4, status: "ended", ends_at: 1.day.ago, booking_type: "private")
    book(ended, @sara, at: 1.day.from_now, sub: sub)

    get "/provider/chats", headers: auth(@owner)
    links = chats.to_h { [ _1["clientName"], _1["link"] ] }
    assert_equal({ "kind" => "package", "bookingType" => "group", "left" => 5, "total" => 8, "nextSessionAt" => nxt.iso8601 }, links["Pam Package"])
    assert_equal "single", links["Nour Ali"]["kind"]
    assert_equal "private", links["Nour Ali"]["bookingType"]
    assert_nil links["Nour Ali"]["left"]
    assert_not_nil links["Nour Ali"]["nextSessionAt"]
    assert_equal "session", links["Eve Ended"]["kind"]
    assert_equal "private", links["Eve Ended"]["bookingType"]
  end

  test "an ended package with no sessions keeps its counts" do
    c = client("Gus Gone")
    package_sub(c, left_used: 4, total: 4, status: "ended", ends_at: 2.days.ago)
    get "/provider/chats", headers: auth(@owner)
    link = chats.find { _1["clientId"] == c.id }["link"]
    assert_equal({ "kind" => "package", "bookingType" => "group", "left" => 0, "total" => 4, "nextSessionAt" => nil }, link)
  end

  test "messages: shape, sender names and roles, own flag, client read of staff messages" do
    conv = conv_for(@nour)
    client_says(conv, @nour, "hello", at: 5.minutes.ago)
    Message.create!(conversation_id: conv.id, sender_type: "staff", sender_id: @owner.id, body: "welcome", sent_at: 4.minutes.ago, read_at: 3.minutes.ago)
    Message.create!(conversation_id: conv.id, sender_type: "staff", sender_id: @sara.id, body: "see you", sent_at: 2.minutes.ago)

    get "/provider/chats/#{@nour.id}/messages", headers: auth(@sara)
    assert_response :ok
    assert_equal conv.id, data["conversationId"]
    assert data["open"]
    assert_equal false, data["hasMore"]
    msgs = data["messages"]
    assert_equal %w[hello welcome see\ you], msgs.map { _1["body"] }
    assert_equal %w[id senderType body photoUrl sentAt fromMe sender read clientRef hidden], msgs.first.keys
    assert_equal({ "name" => "Nour", "role" => "client" }, msgs[0]["sender"])
    assert_equal({ "name" => "Omar", "role" => "owner" }, msgs[1]["sender"])
    assert_equal({ "name" => "Sara", "role" => "coach" }, msgs[2]["sender"])
    assert_equal [ false, false, true ], msgs.map { _1["fromMe"] }
    assert_equal [ false, true, false ], msgs.map { _1["read"] }
  end

  test "trainer owner has no role label" do
    trainer = Provider.create!(name: "Coach Tarek", kind: "trainer", status: "approved")
    tom = GymUser.create!(provider: trainer, name: "Tarek Mansour", phone: "+201012370090", password_hash: HASH, is_owner: true, status: "active")
    c = client("Tia Client")
    book(c, nil, at: 1.day.from_now, provider: trainer)
    Message.create!(conversation_id: conv_for(c, provider: trainer).id, sender_type: "staff", sender_id: tom.id, body: "hi", sent_at: Time.current)

    get "/provider/chats/#{c.id}/messages", headers: auth(tom)
    assert_response :ok
    assert_equal({ "name" => "Tarek", "role" => nil }, data["messages"].first["sender"])
    get "/provider/chats", headers: auth(tom)
    assert_equal [ c.id ], chats.map { _1["clientId"] }
  end

  test "gym gives 404" do
    gym = Provider.create!(name: "Iron Gym", kind: "gym", status: "approved")
    gu = GymUser.create!(provider: gym, name: "Gina", phone: "+201012370091", password_hash: HASH, is_owner: true, status: "active")
    get "/provider/chats", headers: auth(gu)
    assert_response :not_found
    get "/provider/chats/#{@nour.id}/messages", headers: auth(gu)
    assert_response :not_found
    post "/provider/chats/#{@nour.id}/messages", params: { body: "x" }, headers: auth(gu), as: :json
    assert_response :not_found
    post "/provider/chats/#{@nour.id}/read", headers: auth(gu)
    assert_response :not_found
    get "/provider/chats/#{@nour.id}/messages/#{SecureRandom.uuid}/photo", headers: auth(gu)
    assert_response :not_found
  end

  test "an unrelated client is 404" do
    stranger = client("Stan Stranger")
    get "/provider/chats/#{stranger.id}/messages", headers: auth(@owner)
    assert_response :not_found
    get "/provider/chats/not-a-uuid/messages", headers: auth(@owner)
    assert_response :not_found
  end

  test "staff send pushes the client with screen training_chat and providerId; in-app row follows the nutrition rule" do
    post "/provider/chats/#{@nour.id}/messages", params: { body: "Bring your goggles", clientRef: SecureRandom.uuid }, headers: auth(@sara), as: :json
    assert_response :created
    msg = data["message"]
    assert_equal true, msg["fromMe"]
    assert_equal({ "name" => "Sara", "role" => "coach" }, msg["sender"])

    conv = Conversation.training.find_by!(client_id: @nour.id, provider_id: @academy.id)
    stored = Message.find(msg["id"])
    assert_equal [ "staff", @sara.id, conv.id ], [ stored.sender_type, stored.sender_id, stored.conversation_id ]
    assert_in_delta Time.current, conv.reload.last_message_at, 5

    push = OutboxMessage.where(kind: "push").last.payload
    assert_equal({ "type" => "client", "id" => @nour.id }, push["recipient"])
    assert_equal({ "screen" => "training_chat", "conversationId" => conv.id, "providerId" => @academy.id }, push["data"])
    assert_equal({ "ar" => "Swim Academy", "en" => "Swim Academy" }, push["title"])
    assert_equal({ "ar" => "Bring your goggles", "en" => "Bring your goggles" }, push["body"])
    rows = Notification.where(recipient_type: "client", recipient_id: @nour.id, type: "new_message")
    assert_equal 1, rows.count
    assert_equal conv.id, rows.first.data["conversationId"]

    # a second message while the first is unread collapses: no new row, no new push
    assert_no_difference [ "Notification.count", "OutboxMessage.count" ] do
      post "/provider/chats/#{@nour.id}/messages", params: { body: "and a towel" }, headers: auth(@owner), as: :json
    end
    assert_response :created

    # once the client read it, the next message notifies again
    rows.update_all(read_at: Time.current)
    post "/provider/chats/#{@nour.id}/messages", params: { body: "third" }, headers: auth(@owner), as: :json
    assert_equal 2, Notification.where(recipient_id: @nour.id, type: "new_message").count
  end

  test "collapse reset: once the client's new_message row is read, the next staff send pushes again" do
    post "/provider/chats/#{@nour.id}/messages", params: { body: "first" }, headers: auth(@sara), as: :json
    assert_equal 1, OutboxMessage.where(kind: "push").count
    post "/provider/chats/#{@nour.id}/messages", params: { body: "second, collapsed" }, headers: auth(@sara), as: :json
    assert_equal 1, OutboxMessage.where(kind: "push").count

    Notification.where(recipient_type: "client", recipient_id: @nour.id, type: "new_message").update_all(read_at: Time.current)
    post "/provider/chats/#{@nour.id}/messages", params: { body: "third" }, headers: auth(@sara), as: :json
    assert_equal 2, OutboxMessage.where(kind: "push").count
    assert_equal 2, Notification.where(recipient_type: "client", recipient_id: @nour.id, type: "new_message").count
    assert_equal 1, Notification.where(recipient_type: "client", recipient_id: @nour.id, read_at: nil).count
  end

  test "a failure after the photo is stored leaves no file, no message and no push" do
    put_keys = []
    real_put = Storage.current.method(:put)
    swap_method(Storage.current, :put, ->(key, *args, **kw) { put_keys << key; real_put.call(key, *args, **kw) }) do
      swap_method(CoachApp::Outbox, :push!, ->(**) { raise "queue down" }) do
        file = Rack::Test::UploadedFile.new(StringIO.new(JPEG), "image/jpeg", true, original_filename: "a.jpg")
        post "/provider/chats/#{@nour.id}/messages", params: { photo: file }, headers: auth(@sara)
      end
    end
    assert_response :internal_server_error
    assert_equal 1, put_keys.size
    assert_raises(Storage::NotFound) { Storage.current.read(put_keys.first) }
    assert_equal 0, Message.count
    assert_equal 0, OutboxMessage.count
  end

  test "a photo retried with the same clientRef stores one file and one message" do
    ref = SecureRandom.uuid
    2.times do
      file = Rack::Test::UploadedFile.new(StringIO.new(JPEG), "image/jpeg", true, original_filename: "a.jpg")
      post "/provider/chats/#{@nour.id}/messages", params: { photo: file, clientRef: ref }, headers: auth(@sara)
    end
    assert_response :ok
    assert_equal 1, Message.count
    assert_equal 1, OutboxMessage.where(kind: "push").count
  end

  test "an academy coach sees the next session with them; the owner sees the academy's" do
    sooner = 1.day.from_now.change(usec: 0)
    book(@nour, @hany, at: sooner)
    sara_next = Booking.joins(:slot).where(client_id: @nour.id, session_slots: { coach_id: @sara.id }).first.slot.starts_at

    get "/provider/chats", headers: auth(@sara)
    assert_equal sara_next.iso8601, chats.first["link"]["nextSessionAt"]
    get "/provider/chats", headers: auth(@owner)
    assert_equal sooner.iso8601, chats.find { _1["clientId"] == @nour.id }["link"]["nextSessionAt"]
  end

  test "a missing staff user gives an empty sender name, and names are trimmed" do
    conv = conv_for(@nour)
    Message.create!(conversation_id: conv.id, sender_type: "staff", sender_id: SecureRandom.uuid, body: "gone", sent_at: 2.minutes.ago)
    @sara.update!(name: "  Sara  Coach ")
    Message.create!(conversation_id: conv.id, sender_type: "staff", sender_id: @sara.id, body: "hi", sent_at: 1.minute.ago)
    get "/provider/chats/#{@nour.id}/messages", headers: auth(@owner)
    assert_equal [ "", "Sara" ], data["messages"].map { _1["sender"]["name"] }
  end

  test "an inactive client still gets the in-app row but no push" do
    @nour.update!(status: "suspended")
    assert_difference -> { Notification.where(recipient_id: @nour.id).count }, 1 do
      assert_no_difference -> { OutboxMessage.count } do
        post "/provider/chats/#{@nour.id}/messages", params: { body: "hi" }, headers: auth(@sara), as: :json
      end
    end
  end

  test "a photo is stored under chat/<conversation>/, pushed as Photo, and served back" do
    file = Rack::Test::UploadedFile.new(StringIO.new(JPEG), "image/jpeg", true, original_filename: "a.jpg")
    post "/provider/chats/#{@nour.id}/messages", params: { photo: file, clientRef: SecureRandom.uuid }, headers: auth(@sara)
    assert_response :created
    msg = data["message"]
    assert_nil msg["body"]
    assert_equal "/provider/chats/#{@nour.id}/messages/#{msg["id"]}/photo", msg["photoUrl"]
    stored = Message.find(msg["id"])
    assert stored.attachment_key.start_with?("chat/#{stored.conversation_id}/#{stored.id}.jpg")
    assert_equal({ "ar" => "صورة", "en" => "Photo" }, OutboxMessage.where(kind: "push").last.payload["body"])

    get msg["photoUrl"], headers: auth(@owner)
    assert_response :ok
    assert_includes response.media_type, "image/jpeg"
    get msg["photoUrl"], headers: auth(@hany)
    assert_response :not_found
  end

  test "bad photos and bodies are 400 and store nothing" do
    gif = Rack::Test::UploadedFile.new(StringIO.new("GIF89a".b), "image/gif", true, original_filename: "a.gif")
    post "/provider/chats/#{@nour.id}/messages", params: { photo: gif }, headers: auth(@sara)
    assert_response :bad_request
    post "/provider/chats/#{@nour.id}/messages", params: { body: "  " }, headers: auth(@sara), as: :json
    assert_response :bad_request
    post "/provider/chats/#{@nour.id}/messages", params: { body: "x" * 2001 }, headers: auth(@sara), as: :json
    assert_response :bad_request
    post "/provider/chats/#{@nour.id}/messages", params: { body: "x", clientRef: "nope" }, headers: auth(@sara), as: :json
    assert_response :bad_request
    assert_equal 0, Message.count
  end

  test "closed chat gives 409 for text and photo, stores nothing, but history stays readable" do
    late = client("Lena Late")
    book(late, @sara, at: 9.days.ago)
    conv = conv_for(late)
    client_says(conv, late, "thanks", at: 8.days.ago)

    get "/provider/chats", headers: auth(@owner)
    row = chats.find { _1["clientId"] == late.id }
    assert_equal false, row["open"]
    get "/provider/chats/#{late.id}/messages", headers: auth(@sara)
    assert_response :ok
    assert_equal false, data["open"]
    assert_equal 1, data["messages"].size

    post "/provider/chats/#{late.id}/messages", params: { body: "hello?" }, headers: auth(@sara), as: :json
    assert_response :conflict
    assert_equal "chat closed", response.parsed_body["error"]
    file = Rack::Test::UploadedFile.new(StringIO.new(JPEG), "image/jpeg", true, original_filename: "a.jpg")
    post "/provider/chats/#{late.id}/messages", params: { photo: file }, headers: auth(@sara)
    assert_response :conflict
    assert_equal 1, Message.where(conversation_id: conv.id).count
    assert_equal 0, OutboxMessage.count
  end

  test "open rule: a booked session ended 6 days ago is open, an active or ended package counts, a cancelled session does not" do
    six = client("Six Days")
    book(six, @sara, at: 6.days.ago - 1.hour)
    pkg = client("Pkg Ended")
    package_sub(pkg, status: "ended", ends_at: 3.days.ago)
    old_pkg = client("Pkg Old")
    package_sub(old_pkg, status: "ended", ends_at: 8.days.ago)
    cancelled = client("Cancelled")
    book(cancelled, @sara, at: 1.day.from_now, slot_status: "cancelled", sub: package_sub(cancelled, status: "cancelled"))
    unpaid = client("Unpaid")
    package_sub(unpaid, status: "payment_failed")

    get "/provider/chats", headers: auth(@owner)
    open = chats.to_h { [ _1["clientName"], _1["open"] ] }
    assert_equal true, open["Six Days"]
    assert_equal true, open["Pkg Ended"]
    assert_not open.key?("Pkg Old")
    assert_not open.key?("Cancelled")
    assert_not open.key?("Unpaid")
  end

  test "an owner with no conversation yet: viewing and reading create none, closed with none is 404" do
    2.times do
      get "/provider/chats/#{@nour.id}/messages", headers: auth(@owner)
      assert_response :ok
      assert_nil data["conversationId"]
      assert_equal [], data["messages"]
      assert data["open"]
    end
    post "/provider/chats/#{@nour.id}/read", headers: auth(@owner)
    assert_response :ok
    assert_nil data["readAt"]
    assert_equal 0, Conversation.training.where(client_id: @nour.id).count
    old = client("Old Timer")
    package_sub(old, status: "ended", ends_at: 20.days.ago)
    get "/provider/chats/#{old.id}/messages", headers: auth(@owner)
    assert_response :not_found
  end

  test "the first staff message creates the conversation, and reading then works" do
    post "/provider/chats/#{@nour.id}/messages", params: { body: "hello" }, headers: auth(@owner), as: :json
    assert_response :created
    assert_equal 1, Conversation.training.where(client_id: @nour.id).count
    get "/provider/chats/#{@nour.id}/messages", headers: auth(@owner)
    assert_not_nil data["conversationId"]
    assert_equal 1, data["messages"].size
  end

  test "the list leaves out a closed conversation that has no messages" do
    old = client("Old Timer")
    package_sub(old, status: "ended", ends_at: 20.days.ago)
    conv_for(old)
    get "/provider/chats", headers: auth(@owner)
    assert_not_includes chats.map { _1["clientId"] }, old.id
    client_says(Conversation.training.find_by!(client_id: old.id), old, "hi", at: 1.hour.ago)
    get "/provider/chats", headers: auth(@owner)
    assert_includes chats.map { _1["clientId"] }, old.id
  end

  def count_queries
    n = 0
    counter = ->(*, payload) { n += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    n
  end

  test "the list runs a bounded number of queries however many clients there are" do
    [ @nour, @layla ].each { |c| client_says(conv_for(c), c, "hi #{c.full_name}", at: 5.minutes.ago) }
    get "/provider/chats", headers: auth(@owner) # warm up
    few = count_queries { get "/provider/chats", headers: auth(@owner) }
    assert_equal 2, chats.size

    4.times do |i|
      c = client("Extra #{i}")
      book(c, @sara, at: 3.days.from_now)
      conv = conv_for(c)
      client_says(conv, c, "one", at: 10.minutes.ago)
      client_says(conv, c, "two", at: 9.minutes.ago)
    end
    many = count_queries { get "/provider/chats", headers: auth(@owner) }
    assert_equal 6, chats.size
    assert_equal few, many
  end

  test "same clientRef twice stores one message and sends one push" do
    ref = SecureRandom.uuid
    2.times { post "/provider/chats/#{@nour.id}/messages", params: { body: "once", clientRef: ref }, headers: auth(@sara), as: :json }
    assert_response :ok
    assert_equal 1, Message.where(sender_type: "staff").count
    assert_equal 1, OutboxMessage.where(kind: "push").count
    assert_equal 1, Conversation.training.where(client_id: @nour.id).count
  end

  test "one staff read leaves another staff member's unread unchanged" do
    @owner_slot = book(@nour, nil, at: 3.days.from_now)
    conv = conv_for(@nour)
    client_says(conv, @nour, "one", at: 3.minutes.ago)
    client_says(conv, @nour, "two", at: 2.minutes.ago)

    get "/provider/chats", headers: auth(@owner)
    assert_equal 2, chats.find { _1["clientId"] == @nour.id }["unread"]
    post "/provider/chats/#{@nour.id}/read", headers: auth(@sara)
    assert_response :ok
    assert data["readAt"]

    get "/provider/chats", headers: auth(@sara)
    assert_equal 0, chats.first["unread"]
    get "/provider/chats", headers: auth(@owner)
    assert_equal 2, chats.find { _1["clientId"] == @nour.id }["unread"]

    client_says(conv, @nour, "three")
    get "/provider/chats", headers: auth(@sara)
    assert_equal 1, chats.first["unread"]
    assert_equal 1, ConversationStaffRead.where(conversation_id: conv.id).count
    post "/provider/chats/#{@nour.id}/read", headers: auth(@sara)
    assert_equal 1, ConversationStaffRead.where(conversation_id: conv.id).count
    assert_equal 0, Notification.count
  end

  test "pagination: 50 per page, before cursor, oldest first" do
    conv = conv_for(@nour)
    55.times { |i| client_says(conv, @nour, "m#{i}", at: (60 - i).minutes.ago) }
    get "/provider/chats/#{@nour.id}/messages", headers: auth(@owner)
    assert_equal 50, data["messages"].size
    assert_equal true, data["hasMore"]
    assert_equal "m54", data["messages"].last["body"]
    first = data["messages"].first["id"]
    get "/provider/chats/#{@nour.id}/messages", params: { before: first }, headers: auth(@owner)
    assert_equal %w[m0 m1 m2 m3 m4], data["messages"].map { _1["body"] }
    assert_equal false, data["hasMore"]
  end

  test "nutrition conversations are untouched by the staff chat" do
    coach = Coach.create!(phone: "+201012370777", password_hash: "h", full_name: "Nut Coach")
    pkg = coach.coach_packages.create!(name: "P", price_piastres: 1000, duration_days: 30, includes: [ "x" ])
    sub = Subscription.create!(client_id: @nour.id, coach_id: coach.id, package_id: pkg.id, status: "active", price_piastres: 1000,
                               commission_percent: 10, commission_piastres: 100, starts_at: 1.day.ago, ends_at: 30.days.from_now)
    nutrition = Conversation.create!(subscription_id: sub.id, last_message_at: Time.current)
    Message.create!(conversation_id: nutrition.id, sender_type: "client", sender_id: @nour.id, body: "nutrition secret", sent_at: Time.current)

    get "/provider/chats/#{@nour.id}/messages", headers: auth(@owner)
    assert_equal [], data["messages"]
    get "/provider/chats", headers: auth(@owner)
    assert_equal 0, chats.find { _1["clientId"] == @nour.id }["unread"]
  end

  test "an academy coach's chats read no whole table of sessions" do
    # Other places, their sessions all booked by one client of their own.
    crowd = client("Crowd Client")
    Crowd.add(crowd, single_sub(crowd, @academy, 1.day.from_now))
    # A busy academy: many sessions of another coach, each booked by another client.
    sub = Subscription.find_by!(client_id: @layla.id)
    ActiveRecord::Base.lease_connection.execute(<<~SQL)
      INSERT INTO session_slots (provider_id, branch_id, coach_id, kind, starts_at, ends_at, capacity, booked_count, created_at, updated_at)
        SELECT '#{@academy.id}', '#{@branch.id}', '#{@hany.id}', 'group', now() + n * interval '1 hour', now() + n * interval '1 hour' + interval '1 hour', 8, 1, now(), now()
        FROM generate_series(1, 4000) n;
      INSERT INTO clients (id, phone, password_hash, full_name, status, created_at, updated_at)
        SELECT md5('busy-' || s.id)::uuid, '+2011' || lpad(row_number() OVER ()::text, 8, '0'), 'x', 'Busy', 'active', now(), now()
        FROM session_slots s WHERE s.coach_id = '#{@hany.id}' AND s.kind = 'group';
      INSERT INTO bookings (client_id, slot_id, subscription_id, provider_id)
        SELECT md5('busy-' || s.id)::uuid, s.id, '#{sub.id}', s.provider_id FROM session_slots s WHERE s.coach_id = '#{@hany.id}' AND s.kind = 'group';
      ANALYZE clients; ANALYZE session_slots; ANALYZE bookings;
    SQL
    scans = full_scans { get "/provider/chats", headers: auth(@sara) }
    assert_response :ok
    assert_equal [ @nour.id ], chats.map { _1["clientId"] }
    assert_not_includes scans, "session_slots"
  end
end
