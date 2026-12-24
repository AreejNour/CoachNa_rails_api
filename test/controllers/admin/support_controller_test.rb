require "test_helper"

class Admin::SupportControllerTest < ActionDispatch::IntegrationTest
  JPEG = "\xFF\xD8\xFF\xE0fakejpegbytes".b

  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team Admin", password: "Secret123")
    @client = Client.create!(phone: "+201099900001", password_hash: "h", full_name: "Layla Patient")
    @coach = Coach.create!(phone: "+201199900001", password_hash: "h", full_name: "Mona Coach", status: "approved")
  end

  teardown { FileUtils.rm_rf(Rails.root.join("tmp/test-storage/support")) }

  def sign_in
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  def make_ticket(opener = @client, subject: "Refund please", status: "open", topic: "payment",
                  last_activity_at: Time.current, **extra)
    type = opener.is_a?(Coach) ? "coach" : "client"
    ticket = SupportTicket.create!(opener_type: type, opener_id: opener.id, topic: topic, subject: subject,
                                   status: status, last_activity_at: last_activity_at, **extra)
    ticket.messages.create!(author_type: type, author_id: opener.id, body: "First message of #{subject}")
    ticket
  end

  def upload(bytes: JPEG, type: "image/jpeg", name: "a.jpg")
    Rack::Test::UploadedFile.new(StringIO.new(bytes), type, true, original_filename: name)
  end

  # ── auth ─────────────────────────────────────────────────────────────────────

  test "every support page needs an admin session" do
    ticket = make_ticket
    msg = ticket.messages.first

    get admin_support_tickets_path
    assert_redirected_to "/admin/login"
    get admin_support_ticket_path(ticket)
    assert_redirected_to "/admin/login"
    get admin_support_ticket_photo_path(ticket, msg, 0)
    assert_redirected_to "/admin/login"
    post admin_reply_support_ticket_path(ticket), params: { body: "hi" }
    assert_redirected_to "/admin/login"
    assert_equal 1, ticket.messages.count
  end

  # ── index ────────────────────────────────────────────────────────────────────

  test "index defaults to open tickets, oldest waiting first, with opener, topic and count" do
    sign_in
    newer = make_ticket(subject: "Newer open", last_activity_at: 1.hour.ago)
    older = make_ticket(@coach, subject: "Older open", topic: "app", last_activity_at: 1.day.ago)
    make_ticket(subject: "Already answered", status: "answered")
    newer.messages.create!(author_type: "client", author_id: @client.id, body: "again")

    get admin_support_tickets_path
    assert_response :ok
    body = @response.body
    assert_operator body.index("Older open"), :<, body.index("Newer open")
    assert_not_includes body, "Already answered"
    assert_includes body, "Mona Coach"
    assert_includes body, "Layla Patient"
    assert_match(/<td class="right amount">2<\/td>/, body)
    assert_includes body, admin_support_ticket_path(older)
  end

  test "each ticket row has an Open button and a name link to the ticket page" do
    sign_in
    ticket = make_ticket

    get admin_support_tickets_path
    assert_response :ok
    assert_select "a.btn[href=?]", admin_support_ticket_path(ticket), text: "Open"
    assert_select "span.name a[href=?]", admin_support_ticket_path(ticket), text: "Layla Patient"

    get admin_support_ticket_path(ticket)
    assert_response :ok
    assert_includes @response.body, "First message of Refund please"
  end

  test "other statuses list newest activity first; filters narrow by opener, topic and search" do
    sign_in
    make_ticket(subject: "Old closed", status: "closed", last_activity_at: 2.days.ago)
    make_ticket(@coach, subject: "New closed", status: "closed", topic: "app", last_activity_at: 1.hour.ago)

    get admin_support_tickets_path, params: { status: "closed" }
    assert_operator @response.body.index("New closed"), :<, @response.body.index("Old closed")

    get admin_support_tickets_path, params: { status: "all", opener: "coach" }
    assert_includes @response.body, "New closed"
    assert_not_includes @response.body, "Old closed"

    get admin_support_tickets_path, params: { status: "all", topic: "payment" }
    assert_includes @response.body, "Old closed"
    assert_not_includes @response.body, "New closed"

    get admin_support_tickets_path, params: { status: "all", q: "99900001" }
    assert_includes @response.body, "Old closed"
    assert_includes @response.body, "New closed"

    get admin_support_tickets_path, params: { status: "all", q: "layla" }
    assert_includes @response.body, "Old closed"
    assert_not_includes @response.body, "New closed"
  end

  test "the nav shows Support with the open count" do
    sign_in
    make_ticket
    make_ticket(@coach)
    make_ticket(subject: "Working on it", status: "in_progress")
    make_ticket(subject: "Answered one", status: "answered")
    make_ticket(subject: "Resolved one", status: "resolved")

    get admin_support_tickets_path
    assert_select "nav.side a[href=?] .nav-count", admin_support_tickets_path, text: "3"
  end

  # ── show ─────────────────────────────────────────────────────────────────────

  test "show renders the thread with the admin's name, links and the reply form" do
    sign_in
    other = Client.create!(phone: "+201099900002", password_hash: "h", full_name: "Other")
    pkg = @coach.coach_packages.create!(name: "Gold", price_piastres: 1000, duration_days: 30, includes: [ "x" ])
    sub = Subscription.create!(client_id: other.id, coach_id: @coach.id, package_id: pkg.id, status: "active",
                               price_piastres: 1000, commission_percent: 10, commission_piastres: 100,
                               starts_at: 1.day.ago, ends_at: 30.days.from_now)
    ticket = make_ticket(@coach, subscription_id: sub.id)
    ticket.messages.create!(author_type: "admin", author_id: @admin.id, body: "Looking into it")

    get admin_support_ticket_path(ticket)
    assert_response :ok
    body = @response.body
    assert_includes body, "First message of Refund please"
    assert_includes body, "Looking into it"
    assert_includes body, "Team Admin"
    assert_includes body, admin_coach_path(@coach)
    assert_includes body, admin_subscription_path(sub)
    assert_includes body, admin_reply_support_ticket_path(ticket)
    assert_includes body, admin_support_status_path(ticket)
    %w[open in_progress answered resolved closed].each { |v| assert_includes body, %(value="#{v}") }
    assert_select "form.status-chips input[type=radio][name=status]", 5
    assert_select "form.status-chips input[type=radio][checked]", 1
  end

  test "show links a patient's linked payment to its subscription" do
    sign_in
    pkg = @coach.coach_packages.create!(name: "Gold", price_piastres: 25_000, duration_days: 30, includes: [ "x" ])
    sub = Subscription.create!(client_id: @client.id, coach_id: @coach.id, package_id: pkg.id, status: "active",
                               price_piastres: 25_000, commission_percent: 10, commission_piastres: 2_500,
                               starts_at: 1.day.ago, ends_at: 30.days.from_now)
    payment = Payment.create!(client_id: @client.id, purpose: "subscription", subscription_id: sub.id,
                              amount_piastres: 25_000, provider: "paymob", status: "paid")
    ticket = make_ticket(payment_id: payment.id)

    get admin_support_ticket_path(ticket)
    assert_response :ok
    assert_includes @response.body, "EGP 250.00"
    assert_includes @response.body, admin_subscription_path(sub)
    assert_includes @response.body, admin_client_path(@client)
  end

  # ── reply (Review Focus 3) ───────────────────────────────────────────────────

  # A client's notice is one Notify request (Task 14b); Node writes the bell row and the push from it, with the words
  # checked in coaches_api src/notify/catalog/support-reviews.test.ts and the comparison.
  def assert_support_request(ticket, event)
    request = OutboxMessage.last
    assert_equal "notify", request.kind
    assert_equal({ "v" => 1, "type" => "support.reply.client", "channels" => %w[in_app push], "to" => { "type" => "client", "id" => @client.id },
                   "refs" => { "ticketId" => ticket.id }, "facts" => { "event" => event } }, request.payload)
  end

  test "an admin reply sets answered and enqueues one notify request for the client" do
    sign_in
    ticket = make_ticket(last_activity_at: 1.day.ago)

    assert_difference -> { Notification.count } => 0, -> { OutboxMessage.count } => 1 do
      post admin_reply_support_ticket_path(ticket), params: { body: "  Refunded today  ", photos: [ upload ] }
    end
    assert_redirected_to admin_support_ticket_path(ticket)

    ticket.reload
    assert_equal "answered", ticket.status
    assert_operator ticket.last_activity_at, :>, 1.minute.ago
    msg = ticket.messages.last
    assert_equal [ "admin", @admin.id, "Refunded today" ], [ msg.author_type, msg.author_id, msg.body ]
    assert_match %r{\Asupport/#{ticket.id}/[0-9a-f-]{36}\.jpg\z}, msg.photo_keys.first

    assert_support_request(ticket, "reply")
  end

  test "a reply to a nutrition coach's ticket keeps today's bell row and push" do
    sign_in
    ticket = make_ticket(@coach)
    assert_difference -> { Notification.count } => 1, -> { OutboxMessage.count } => 1 do
      post admin_reply_support_ticket_path(ticket), params: { body: "Done" }
    end
    note = Notification.last
    assert_equal [ "coach", @coach.id, "support_reply" ], [ note.recipient_type, note.recipient_id, note.type ]
    assert_equal [ "ردّ فريق الدعم على طلبك", "Support replied to your ticket" ], [ note.title, note.title_en ]
    assert_equal [ "Refund please", "Refund please" ], [ note.body, note.body_en ]
    assert_equal({ "ticketId" => ticket.id, "screen" => "support_ticket" }, note.data)
    push = OutboxMessage.last
    assert_equal "push", push.kind
    assert_equal({ "type" => "coach", "id" => @coach.id }, push.payload["recipient"])
    assert_equal note.id, push.payload["notificationId"]
  end

  test "an empty reply writes nothing and shows an error" do
    sign_in
    ticket = make_ticket
    assert_no_difference -> { SupportMessage.count } do
      assert_no_difference -> { OutboxMessage.count } do
        post admin_reply_support_ticket_path(ticket), params: { body: "  " }
      end
    end
    assert_response :unprocessable_entity
    assert_equal "open", ticket.reload.status
    assert_includes @response.body, "flash alert"
  end

  # ── status control ───────────────────────────────────────────────────────────

  test "resolved stamps resolved_at, clears closed_at, keeps last_activity_at and sends one notify request" do
    sign_in
    ticket = make_ticket(status: "closed", closed_at: 1.day.ago, last_activity_at: 2.days.ago)
    activity = ticket.reload.last_activity_at

    assert_difference -> { Notification.count } => 0, -> { OutboxMessage.count } => 1 do
      post admin_support_status_path(ticket), params: { status: "resolved" }
    end
    assert_redirected_to admin_support_ticket_path(ticket)
    ticket.reload
    assert_equal "resolved", ticket.status
    assert_in_delta Time.current, ticket.resolved_at, 5
    assert_nil ticket.closed_at
    assert_equal activity, ticket.last_activity_at

    assert_support_request(ticket, "resolved")
  end

  test "closed on a client's ticket sends one notify request with the closed event" do
    sign_in
    ticket = make_ticket(status: "answered")
    assert_difference -> { Notification.count } => 0, -> { OutboxMessage.count } => 1 do
      post admin_support_status_path(ticket), params: { status: "closed" }
    end
    assert_support_request(ticket, "closed")
  end

  test "setting the status the ticket already has is a no-op" do
    sign_in
    stamp = 3.days.ago.change(usec: 0)
    %w[resolved closed].each do |value|
      ticket = make_ticket(subject: "Same #{value}", status: value,
                           resolved_at: (stamp if value == "resolved"), closed_at: (stamp if value == "closed"))
      assert_no_difference -> { Notification.count } do
        assert_no_difference -> { OutboxMessage.count } do
          post admin_support_status_path(ticket), params: { status: value }
        end
      end
      assert_redirected_to admin_support_ticket_path(ticket)
      follow_redirect!
      assert_includes @response.body, "Status unchanged"
      ticket.reload
      assert_equal stamp, ticket.resolved_at || ticket.closed_at
    end
  end

  test "closed stamps closed_at, clears resolved_at and sends one push with the closed copy" do
    sign_in
    ticket = make_ticket(@coach, status: "resolved", resolved_at: 1.day.ago)

    assert_difference -> { Notification.count } => 1, -> { OutboxMessage.count } => 1 do
      post admin_support_status_path(ticket), params: { status: "closed" }
    end
    ticket.reload
    assert_equal "closed", ticket.status
    assert_in_delta Time.current, ticket.closed_at, 5
    assert_nil ticket.resolved_at
    note = Notification.last
    assert_equal [ "coach", @coach.id ], [ note.recipient_type, note.recipient_id ]
    assert_equal [ "تم إغلاق طلبك", "Your ticket was closed" ], [ note.title, note.title_en ]
  end

  test "in_progress, open and answered send nothing and clear both stamps" do
    sign_in
    ticket = make_ticket(status: "resolved", resolved_at: 1.day.ago)
    %w[in_progress open answered].each do |value|
      assert_no_difference -> { Notification.count } do
        assert_no_difference -> { OutboxMessage.count } do
          post admin_support_status_path(ticket), params: { status: value }
        end
      end
      ticket.reload
      assert_equal value, ticket.status
      assert_nil ticket.resolved_at
      assert_nil ticket.closed_at
    end
  end

  test "an invalid status is 422 and the ticket is unchanged" do
    sign_in
    ticket = make_ticket(status: "answered")
    assert_no_difference -> { Notification.count } do
      post admin_support_status_path(ticket), params: { status: "bogus" }
    end
    assert_response :unprocessable_entity
    post admin_support_status_path(ticket), params: {}
    assert_response :unprocessable_entity
    ticket.reload
    assert_equal "answered", ticket.status
    assert_nil ticket.resolved_at
    assert_nil ticket.closed_at
  end

  test "the status route needs an admin session" do
    ticket = make_ticket
    post admin_support_status_path(ticket), params: { status: "resolved" }
    assert_redirected_to "/admin/login"
    assert_equal "open", ticket.reload.status
  end

  test "an admin reply on a resolved ticket sets answered and clears resolved_at" do
    sign_in
    ticket = make_ticket(status: "resolved", resolved_at: 1.day.ago)
    post admin_reply_support_ticket_path(ticket), params: { body: "More info" }
    ticket.reload
    assert_equal "answered", ticket.status
    assert_nil ticket.resolved_at
  end

  test "index defaults to needs attention: open and in progress; each status filters" do
    sign_in
    make_ticket(subject: "T open")
    make_ticket(subject: "T progress", status: "in_progress")
    make_ticket(subject: "T answered", status: "answered")
    make_ticket(subject: "T resolved", status: "resolved")
    make_ticket(subject: "T closed", status: "closed")

    get admin_support_tickets_path
    assert_includes @response.body, "T open"
    assert_includes @response.body, "T progress"
    %w[answered resolved closed].each { |s| assert_not_includes @response.body, "T #{s}" }

    get admin_support_tickets_path, params: { status: "resolved" }
    assert_includes @response.body, "T resolved"
    assert_not_includes @response.body, "T open"
    get admin_support_tickets_path, params: { status: "in_progress" }
    assert_includes @response.body, "T progress"
    assert_not_includes @response.body, "T open"
    get admin_support_tickets_path, params: { status: "all" }
    %w[open progress answered resolved closed].each { |s| assert_includes @response.body, "T #{s}" }
  end

  test "status pills are coloured per status" do
    pill_helper = Class.new { include ActionView::Helpers::TagHelper; include AdminHelper }.new
    { "open" => "warn", "in_progress" => "warn", "answered" => "ok", "resolved" => "ok", "closed" => "muted" }.each do |status, kind|
      assert_includes pill_helper.status_pill(status), %(class="pill #{kind}")
    end
    assert_includes pill_helper.status_pill("in_progress"), "In progress"
  end

  # ── photos (Review Focus 5) ──────────────────────────────────────────────────

  test "photo streams inline for a raster image, with nosniff and no-store" do
    sign_in
    ticket = make_ticket
    msg = ticket.messages.create!(author_type: "client", author_id: @client.id, photo_keys: [ "support/#{ticket.id}/a.jpg" ])

    swap_method(Storage.current, :download_url, ->(_k, _t) { nil }) do
      swap_method(Storage.current, :read, ->(_k) { "IMG" }) { get admin_support_ticket_photo_path(ticket, msg, 0) }
    end
    assert_response :ok
    assert_equal "image/jpeg", @response.media_type
    assert_equal "nosniff", @response.headers["X-Content-Type-Options"]
    assert_equal "no-store", @response.headers["Cache-Control"]
  end

  test "photo of an unknown type is a download, never inline" do
    sign_in
    ticket = make_ticket
    msg = ticket.messages.create!(author_type: "client", author_id: @client.id, photo_keys: [ "support/#{ticket.id}/a.html" ])

    swap_method(Storage.current, :download_url, ->(_k, _t) { nil }) do
      swap_method(Storage.current, :read, ->(_k) { "<script>" }) { get admin_support_ticket_photo_path(ticket, msg, 0) }
    end
    assert_response :ok
    assert_equal "application/octet-stream", @response.media_type
    assert_match(/\Aattachment/, @response.headers["Content-Disposition"])
  end

  test "photo of a message from another ticket, or out of range, is 404" do
    sign_in
    mine = make_ticket
    other = make_ticket(@coach)
    foreign = other.messages.create!(author_type: "coach", author_id: @coach.id, photo_keys: [ "support/#{other.id}/a.jpg" ])

    get admin_support_ticket_photo_path(mine, foreign, 0)
    assert_response :not_found
    get admin_support_ticket_photo_path(other, foreign, 1)
    assert_response :not_found
  end

  # ── links in ─────────────────────────────────────────────────────────────────

  test "the client and coach pages list their support tickets" do
    sign_in
    client_ticket = make_ticket(subject: "Client issue")
    coach_ticket = make_ticket(@coach, subject: "Coach issue")

    get admin_client_path(@client)
    assert_includes @response.body, "Support tickets"
    assert_includes @response.body, admin_support_ticket_path(client_ticket)
    assert_not_includes @response.body, "Coach issue"

    get admin_coach_path(@coach)
    assert_includes @response.body, "Support tickets"
    assert_includes @response.body, admin_support_ticket_path(coach_ticket)
    assert_not_includes @response.body, "Client issue"
  end

  test "a ticket about a training payment or subscription links to the client, not to a page that doesn't exist" do
    sign_in
    provider = Provider.create!(name: "Swim", kind: "academy", status: "approved")
    sub = Subscription.create!(client_id: @client.id, partner_type: "training", provider_id: provider.id, status: "active", price_piastres: 25_000,
                               commission_percent: 10, commission_piastres: 2_500, starts_at: 1.day.ago, ends_at: 30.days.from_now)
    payment = Payment.create!(client_id: @client.id, purpose: "subscription", subscription_id: sub.id, amount_piastres: 25_000, provider: "paymob", status: "paid")
    [ { payment_id: payment.id }, { subscription_id: sub.id } ].each do |about|
      get admin_support_ticket_path(make_ticket(**about))
      assert_response :ok
      assert_select "a[href='#{admin_subscription_path(sub)}']", 0
      field = Nokogiri::HTML(@response.body).css(".field").find { _1.at_css(".k")&.text == "About" }
      assert_equal [ admin_client_path(@client) ], field.css("a").map { _1["href"] }
      assert_includes field.text, "Swim"
    end
  end
end
