require "test_helper"

# The list of notifications of a private coach, an academy owner or one of its coaches.
class ProviderApp::NotificationsControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @academy = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved")
    @owner = member(@academy, "Owner", "+201012363099", is_owner: true)
    @sara = member(@academy, "Sara", "+201012363001")
  end

  def member(provider, name, phone, **more) = GymUser.create!(provider: provider, name: name, phone: phone, password_hash: HASH, status: "active", **more)
  def auth(user) = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(user.id)}" }
  def data = response.parsed_body["data"]

  def note(type = "new_booking", to: @owner, at: Time.current, read: false, **more)
    Notification.create!({ recipient_type: "provider", recipient_id: to.id, type: type, title: "عنوان", title_en: "Title", body: "نص",
                           body_en: "Body", data: {}, created_at: at, read_at: (at if read) }.merge(more))
  end

  def list(query = {}, as_user: @owner)
    get "/provider/notifications", params: { lang: "en" }.merge(query), headers: auth(as_user)
    data["notifications"].map { _1["id"] }
  end

  test "their own, newest first, in their language, for 90 days" do
    old = note(at: 89.days.ago)
    new = note(at: 1.hour.ago, data: { screen: "provider_sessions", slotId: "s1" })
    note(at: 91.days.ago)
    note(to: @sara)
    Notification.create!(recipient_type: "coach", recipient_id: @owner.id, type: "new_client", title: "x", body: "y")

    assert_equal [ new.id, old.id ], list
    assert_equal [ "Title", "Body", nil, { "screen" => "provider_sessions", "slotId" => "s1" } ], data["notifications"].first.values_at("title", "body", "readAt", "data")
    assert_nil data["nextBefore"]
    list({ lang: "ar" })
    assert_equal "عنوان", data["notifications"].first["title"]
  end

  test "filters: about, not read, coach, dates and words" do
    sale = note("package_sold", at: 1.hour.ago)
    review = note("new_review", at: 2.hours.ago, read: true, data: { coachId: @sara.id }, body_en: "Always on time")
    moved = note("session_switched", at: 3.days.ago, data: { coachId: @sara.id })
    joined = note("coach_joined", at: 4.days.ago, read: true)
    { { about: "payments" } => [ sale ], { about: "reviews" } => [ review ], { about: "sessions" } => [ moved ], { about: "team" } => [ joined ],
      { unread: "1" } => [ sale, moved ], { coachId: @sara.id } => [ review, moved ], { from: 1.day.ago.iso8601 } => [ sale, review ],
      { to: 1.day.ago.iso8601 } => [ moved, joined ], { q: "on time" } => [ review ], { q: "100%" } => [] }.each do |query, want|
      assert_equal want.map(&:id), list(query), query.inspect
    end
  end

  test "pages" do
    made = Array.new(3) { |i| note(at: i.minutes.ago) }
    size = CoachApp::Notifications::PAGE_SIZE
    silence_warnings { CoachApp::Notifications.const_set(:PAGE_SIZE, 2) }
    assert_equal made.first(2).map(&:id), list
    assert_equal [ made.last.id ], list({ before: data["nextBefore"] })
  ensure
    silence_warnings { CoachApp::Notifications.const_set(:PAGE_SIZE, size) }
  end

  test "reading one, then all, and the bell's count" do
    one = note
    note
    note(at: 91.days.ago)
    get "/provider/notifications/unread-count", headers: auth(@owner)
    assert_equal 2, data["count"]
    post "/provider/notifications/#{one.id}/read", headers: auth(@owner)
    assert_response :ok
    assert_not_nil one.reload.read_at
    post "/provider/notifications/read-all", headers: auth(@owner)
    get "/provider/notifications/unread-count", headers: auth(@owner)
    assert_equal 0, data["count"]
  end

  test "an academy coach reads theirs, and nobody reads another's" do
    mine = note(to: @sara)
    assert_equal [ mine.id ], list(as_user: @sara)
    post "/provider/notifications/#{mine.id}/read", headers: auth(@owner)
    assert_response :not_found
    post "/provider/notifications/nonsense/read", headers: auth(@owner)
    assert_response :not_found
  end

  test "nonsense filters are a 400" do
    [ { about: "x" }, { from: "x" }, { before: "x" } ].each do |query|
      get "/provider/notifications", params: query, headers: auth(@owner)
      assert_response :bad_request, query.inspect
    end
  end

  test "what Rails sends is kept too, except for a gym" do
    gym = Provider.create!(name: "Gym", kind: "gym", status: "approved")
    boss = member(gym, "Boss", "+201012363050", is_owner: true)
    [ [ @owner, 1 ], [ boss, 0 ] ].each do |user, rows|
      assert_difference -> { OutboxMessage.where(kind: "push").count }, 1 do
        assert_difference -> { Notification.where(recipient_type: "provider", recipient_id: user.id, type: "coach_status").count }, rows do
          CoachApp::Outbox.push!(payload: { recipient: { type: "provider", id: user.id }, title: { ar: "ع", en: "T" }, body: { ar: "ن", en: "B" },
                                            data: { screen: "provider_home" } }, type: "coach_status")
        end
      end
    end
  end

  test "the owner hears when a coach joins" do
    lina = GymUser.create!(provider: @academy, name: "Lina Adel", phone: "+201012363002", status: "invited")
    code = ProviderApp::Otp.create(lina.phone)[:code]
    ProviderApp::Activation.activate(phone: "01012363002", country: "EG", code: code, password: "Secret@123")
    # Through the notification service, which writes the row (the words and screen are Node's: src/notify/catalog/places.ts).
    request = OutboxMessage.where(kind: "notify").where("payload->>'type' = 'academy_coach.joined'").sole.payload
    assert_equal [ "academy_coach.joined", %w[in_app push], { "type" => "provider", "id" => @owner.id }, { "gymUserId" => lina.id } ],
                 request.values_at("type", "channels", "to", "refs")
  end
end
