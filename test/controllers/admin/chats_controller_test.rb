require "test_helper"

class Admin::ChatsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team Admin", password: "Secret123")
    @seq = 0
  end

  def sign_in
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  # Builds client + coach + subscription + conversation; returns the conversation.
  def make_conversation(client_name: "Layla Hassan", client_phone: nil, coach_name: "Mona Coach", status: "active",
                        last_message_at: Time.current)
    @seq += 1
    client = Client.create!(phone: client_phone || "+2010000100#{@seq.to_s.rjust(2, '0')}", password_hash: "h",
                            full_name: client_name)
    coach = Coach.create!(full_name: coach_name, phone: "+2011000100#{@seq.to_s.rjust(2, '0')}", password_hash: "h",
                          status: "approved")
    pkg = CoachPackage.create!(coach: coach, name: "Gold Plan", price_piastres: 50_000, duration_days: 30, includes: {})
    sub = Subscription.create!(client: client, coach: coach, package_id: pkg.id, status: status,
                               price_piastres: 50_000, commission_percent: 10, commission_piastres: 5_000,
                               starts_at: Time.current, ends_at: 30.days.from_now)
    Conversation.create!(subscription: sub, last_message_at: last_message_at)
  end

  def say(conv, sender_type, body: nil, at: Time.current, **extra)
    sender = sender_type == "coach" ? conv.subscription.coach : conv.subscription.client
    Message.create!(conversation: conv, sender_type: sender_type, sender_id: sender.id, body: body, sent_at: at, **extra)
  end

  # ── auth ─────────────────────────────────────────────────────────────────────

  test "every chats page redirects to login without an admin session" do
    conv = make_conversation
    msg = say(conv, "client", attachment_key: "chat/a.jpg", attachment_mime: "image/jpeg")

    get admin_chats_path
    assert_redirected_to "/admin/login"
    get admin_chat_path(conv)
    assert_redirected_to "/admin/login"
    get admin_chat_message_photo_path(conv, msg)
    assert_redirected_to "/admin/login"
    assert_equal 0, AdminChatView.count
  end

  # ── index ────────────────────────────────────────────────────────────────────

  test "index shows the preview, the count and the people" do
    sign_in
    conv = make_conversation
    say(conv, "client", body: "Hello coach", at: 3.minutes.ago)
    say(conv, "coach", body: "Hi " + ("x" * 100), at: 1.minute.ago)

    get admin_chats_path
    assert_response :ok
    assert_includes @response.body, "Layla Hassan"
    assert_includes @response.body, "Mona Coach"
    assert_includes @response.body, "Gold Plan"
    assert_includes @response.body, "Hi " + ("x" * 74) + "..."
    assert_not_includes @response.body, "x" * 75
    assert_match(/<td class="right amount">2<\/td>/, @response.body)
  end

  test "admin chats ignore training conversations" do
    sign_in
    nutrition = make_conversation(client_name: "Nutrition Nora")
    say(nutrition, "client", body: "nutrition hello")
    client = Client.create!(phone: "+201000999001", password_hash: "h", full_name: "Training Tina")
    provider = Provider.create!(name: "Acme Academy", kind: "academy", status: "approved")
    training = Conversation.create!(kind: "training", client_id: client.id, provider_id: provider.id,
                                    last_message_at: Time.current)
    msg = Message.create!(conversation: training, sender_type: "client", sender_id: client.id,
                          attachment_key: "chat/a.jpg", attachment_mime: "image/jpeg", sent_at: Time.current)

    get admin_chats_path
    assert_response :ok
    assert_includes response.body, "Nutrition Nora"
    assert_not_includes response.body, "Training Tina"

    get admin_chat_path(training)
    assert_response :not_found
    get admin_chat_message_photo_path(training, msg)
    assert_response :not_found
    assert_equal 0, AdminChatView.where(conversation_id: training.id).count
  end

  test "index shows Photo for a photo-only last message" do
    sign_in
    conv = make_conversation
    say(conv, "client", attachment_key: "chat/a.jpg", attachment_mime: "image/jpeg")

    get admin_chats_path
    assert_match(%r{<use href="#i-camera" /></svg> Photo}, @response.body)
  end

  test "a conversation with no messages is not listed" do
    sign_in
    make_conversation(client_name: "Silent Client")
    shown = make_conversation(client_name: "Talking Client")
    say(shown, "client", body: "hi")

    get admin_chats_path
    assert_includes @response.body, "Talking Client"
    assert_not_includes @response.body, "Silent Client"
  end

  test "index shows an empty state" do
    sign_in
    get admin_chats_path
    assert_includes @response.body, "No chats yet"
  end

  test "index is ordered newest last message first" do
    sign_in
    old = make_conversation(client_name: "Older Chat", last_message_at: 2.days.ago)
    new = make_conversation(client_name: "Newer Chat", last_message_at: 1.hour.ago)
    say(old, "client", body: "a")
    say(new, "client", body: "b")

    get admin_chats_path
    assert_operator @response.body.index("Newer Chat"), :<, @response.body.index("Older Chat")
  end

  test "search matches a patient's phone and a coach's name" do
    sign_in
    a = make_conversation(client_name: "Alpha Client", client_phone: "+201099988877", coach_name: "Coach One")
    b = make_conversation(client_name: "Beta Client", coach_name: "Zainab Special")
    c = make_conversation(client_name: "Gamma Client", coach_name: "Coach Three")
    [ a, b, c ].each { |conv| say(conv, "client", body: "hi") }

    get admin_chats_path, params: { q: "99988877" }
    assert_includes @response.body, "Alpha Client"
    assert_not_includes @response.body, "Beta Client"

    get admin_chats_path, params: { q: "zainab" }
    assert_includes @response.body, "Beta Client"
    assert_not_includes @response.body, "Alpha Client"
    assert_not_includes @response.body, "Gamma Client"
  end

  test "status filter narrows the list" do
    sign_in
    a = make_conversation(client_name: "Active One", status: "active")
    e = make_conversation(client_name: "Ended One", status: "ended")
    [ a, e ].each { |conv| say(conv, "client", body: "hi") }

    get admin_chats_path, params: { status: "ended" }
    assert_includes @response.body, "Ended One"
    assert_not_includes @response.body, "Active One"
  end

  # ── show ─────────────────────────────────────────────────────────────────────

  test "show renders bubbles in order with sender names and Seen" do
    sign_in
    conv = make_conversation
    say(conv, "coach", body: "Second message", at: 1.hour.ago)
    say(conv, "client", body: "First message", at: 2.hours.ago, read_at: 90.minutes.ago)

    get admin_chat_path(conv)
    assert_response :ok
    body = @response.body
    assert_operator body.index("First message"), :<, body.index("Second message")
    assert_includes body, "Layla Hassan"
    assert_includes body, "Mona Coach"
    assert_equal 1, body.scan("Seen").size
    assert_includes body, "Viewed by"
  end

  test "show opens a photo thumbnail linking to the photo route" do
    sign_in
    conv = make_conversation
    msg = say(conv, "client", attachment_key: "chat/a.jpg", attachment_mime: "image/jpeg")

    get admin_chat_path(conv)
    assert_includes @response.body, admin_chat_message_photo_path(conv, msg)
  end

  test "opening a chat records exactly one view per page load" do
    sign_in
    conv = make_conversation
    say(conv, "client", body: "hi")

    assert_difference -> { AdminChatView.where(conversation_id: conv.id, admin_id: @admin.id).count }, 1 do
      get admin_chat_path(conv)
    end
    assert_difference -> { AdminChatView.where(conversation_id: conv.id).count }, 1 do
      get admin_chat_path(conv)
    end
    assert_includes @response.body, "Team Admin"
  end

  test "the index and photo routes record no views" do
    sign_in
    conv = make_conversation
    msg = say(conv, "client", attachment_key: "chat/a.jpg", attachment_mime: "image/jpeg")

    assert_no_difference -> { AdminChatView.count } do
      get admin_chats_path
      swap_method(Storage.current, :download_url, ->(_k, _t) { nil }) do
        swap_method(Storage.current, :read, ->(_k) { "IMG" }) { get admin_chat_message_photo_path(conv, msg) }
      end
    end
  end

  test "viewed-by lists the last 20 views newest first" do
    sign_in
    conv = make_conversation
    say(conv, "client", body: "hi")
    25.times { |i| AdminChatView.create!(admin_id: @admin.id, conversation_id: conv.id, viewed_at: (i + 1).days.ago) }

    get admin_chat_path(conv)
    assert_equal 20, @response.body.scan(/class="field"><span class="k">Team Admin/).size
  end

  # ── photo ────────────────────────────────────────────────────────────────────

  test "photo streams the attachment with no-store" do
    sign_in
    conv = make_conversation
    msg = say(conv, "client", attachment_key: "chat/a.jpg", attachment_mime: "image/jpeg")

    swap_method(Storage.current, :download_url, ->(_k, _t) { nil }) do
      swap_method(Storage.current, :read, ->(_k) { "IMG" }) { get admin_chat_message_photo_path(conv, msg) }
    end
    assert_response :ok
    assert_equal "no-store", @response.headers["Cache-Control"]
    assert_equal "image/jpeg", @response.media_type
    assert_equal "IMG", @response.body
  end

  test "photo with a non-raster mime is never served inline as that type" do
    sign_in
    conv = make_conversation
    [ "text/html", "image/svg+xml" ].each do |mime|
      msg = say(conv, "client", attachment_key: "chat/x.bin", attachment_mime: mime)
      swap_method(Storage.current, :download_url, ->(_k, _t) { nil }) do
        swap_method(Storage.current, :read, ->(_k) { "<script>alert(1)</script>" }) do
          get admin_chat_message_photo_path(conv, msg)
        end
      end
      assert_response :ok
      assert_equal "application/octet-stream", @response.media_type, mime
      assert_match(/\Aattachment/, @response.headers["Content-Disposition"], mime)
      assert_equal "nosniff", @response.headers["X-Content-Type-Options"]
    end
  end

  test "photo for a message from another conversation is 404" do
    sign_in
    mine = make_conversation
    other = make_conversation
    foreign = say(other, "client", attachment_key: "chat/secret.jpg", attachment_mime: "image/jpeg")

    get admin_chat_message_photo_path(mine, foreign)
    assert_response :not_found
  end

  test "photo for a text-only message is 404" do
    sign_in
    conv = make_conversation
    msg = say(conv, "client", body: "just text")

    get admin_chat_message_photo_path(conv, msg)
    assert_response :not_found
  end

  # ── links in ─────────────────────────────────────────────────────────────────

  test "the subscription page links to the chat only when a conversation exists" do
    sign_in
    conv = make_conversation
    sub = conv.subscription

    get admin_subscription_path(sub)
    assert_includes @response.body, "View chat"
    assert_includes @response.body, admin_chat_path(conv)

    conv.destroy!
    get admin_subscription_path(sub)
    assert_not_includes @response.body, "View chat"
  end

  test "the client and coach pages link to the chat" do
    sign_in
    conv = make_conversation
    sub = conv.subscription

    get admin_client_path(sub.client)
    assert_includes @response.body, admin_chat_path(conv)
    get admin_coach_path(sub.coach, tab: "clients")
    assert_includes @response.body, admin_chat_path(conv)
  end

  test "the nav shows Chats" do
    sign_in
    get admin_chats_path
    assert_select "nav.side a.active[href=?]", admin_chats_path, text: /Chats/
  end
end
