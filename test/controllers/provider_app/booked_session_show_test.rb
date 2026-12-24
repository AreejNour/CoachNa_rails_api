require "test_helper"
require "support/trips"

# GET /provider/sessions/:slot_id: one session, with who is booked, what changed and its reviews.
class ProviderApp::BookedSessionShowTest < ActionDispatch::IntegrationTest
  include Trips
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze
  # GET /provider/sessions/:id with 3 clients booked, measured before quick book link M2 (2026-12-25).
  SESSION_PAGE_TRIPS = 11

  setup do
    @academy = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @branch = Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201012361099", password_hash: HASH,
                             is_owner: true, status: "active")
    @sara = GymUser.create!(provider: @academy, name: "Sara", phone: "+201012361001", password_hash: HASH, status: "active")
    @omar = GymUser.create!(provider: @academy, name: "Omar", phone: "+201012361002", password_hash: HASH, status: "active")
    @phone_seq = 0
  end

  def headers_for(user) = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(user.id)}" }
  def show(slot, as_user: @owner) = get("/provider/sessions/#{slot.id}", headers: headers_for(as_user), as: :json)
  def session_json = response.parsed_body.dig("data", "session")

  def slot_for(coach_id, at:, provider: @academy, branch: @branch)
    SessionSlot.create!(sport_id: sport_id("swimming"), provider: provider, branch: branch, coach_id: coach_id, kind: "group",
                        starts_at: at, ends_at: at + 1.hour, capacity: 10)
  end

  def book(slot, name:, subscription_id: SecureRandom.uuid)
    @phone_seq += 1
    client = Client.create!(phone: format("+2010998%05d", @phone_seq), password_hash: HASH, full_name: name)
    Booking.create!(client: client, slot: slot, provider: slot.provider, subscription_id: subscription_id, status: "booked")
  end

  def subscribe(booking, package: nil, total: 1, used: 0)
    sub = Subscription.create!(client_id: booking.client_id, partner_type: "training", provider_id: @academy.id,
                               provider_package_id: package&.id, status: "active", price_piastres: 1000,
                               commission_percent: 10, commission_piastres: 100, sessions_total: total, sessions_used: used,
                               starts_at: 1.day.ago, ends_at: 29.days.from_now)
    booking.update!(subscription_id: sub.id)
  end

  test "any of the provider's sessions, however old or far, also with nobody booked" do
    [ slot_for(nil, at: 60.days.ago), slot_for(nil, at: 50.days.from_now) ].each do |slot|
      show(slot)
      assert_response :ok
      assert_equal slot.id, session_json["slotId"]
      assert_equal [], session_json["bookings"]
    end
  end

  test "who is booked, with the client id and what they paid with" do
    slot = slot_for(nil, at: 1.day.from_now)
    package = ProviderPackage.create!(sport_id: sport_id("swimming"), provider: @academy, name: "8 sessions", duration_days: 30, price_piastres: 1000,
                                      session_count: 8, booking_type: "group")
    mona = book(slot, name: "Mona Ali")
    subscribe(mona, package: package, total: 8, used: 3)
    subscribe(book(slot, name: "Sara Adel"))
    book(slot, name: "Nour Samy") # its subscription row is missing

    show(slot)

    rows = session_json["bookings"].index_by { _1["clientFirstName"] }
    assert_equal mona.client_id, rows["Mona"]["clientId"]
    assert_equal({ "kind" => "package", "left" => 5, "total" => 8 }, rows["Mona"]["plan"])
    assert_equal({ "kind" => "single", "left" => nil, "total" => nil }, rows["Sara"]["plan"])
    assert rows["Nour"].key?("plan")
    assert_nil rows["Nour"]["plan"]
  end

  test "what changed, oldest first, and who did it" do
    slot = slot_for(nil, at: 3.days.from_now)
    was = 1.day.from_now.change(usec: 0)
    slot.update!(rescheduled_at: 2.days.ago, rescheduled_from: was, rescheduled_by: @owner.id, reschedule_note: "Pool closed",
                 coach_changed_at: 3.days.ago, coach_changed_from_name: "Omar", coach_changed_by: SecureRandom.uuid,
                 coach_changed_by_admin: true)

    show(slot)

    coach, moved = session_json["changes"]
    assert_equal %w[coach_changed moved], [ coach["kind"], moved["kind"] ]
    assert_equal "Omar", coach["from"]
    assert_equal({ "type" => "coachna", "name" => nil }, coach["by"])
    assert_equal was, Time.iso8601(moved["from"])
    assert_equal "Pool closed", moved["note"]
    assert_equal({ "type" => "you", "name" => "Owner" }, moved["by"])
  end

  test "a colleague's change carries their name" do
    slot = slot_for(@sara.id, at: 3.days.from_now)
    slot.update!(rescheduled_at: 1.day.ago, rescheduled_from: 1.day.from_now, rescheduled_by: @owner.id)
    show(slot, as_user: @sara)
    assert_equal({ "type" => "staff", "name" => "Owner" }, session_json["changes"].first["by"])
  end

  test "a change by someone who no longer exists has no name and still loads" do
    slot = slot_for(nil, at: 3.days.from_now)
    slot.update!(status: "cancelled", cancelled_at: Time.current, cancelled_by: SecureRandom.uuid, cancel_reason: "Rain")
    show(slot)
    assert_response :ok
    change = session_json["changes"].first
    assert_equal [ "cancelled", "Rain", nil ], change.values_at("kind", "note", "by")
  end

  test "a time closed by a weekly schedule edit is not listed as a change" do
    slot = slot_for(nil, at: 3.days.from_now)
    slot.update!(status: "cancelled", cancelled_at: Time.current, cancelled_by: nil)
    show(slot)
    assert_equal [], session_json["changes"]
  end

  test "the owner sees its visible reviews; its coach doesn't" do
    slot = slot_for(@sara.id, at: 2.days.ago)
    { "visible" => 4, "hidden" => 1 }.each do |status, rating|
      booking = book(slot, name: "Mona Ali")
      TrainingReview.create!(client: booking.client, provider: @academy, coach_id: @sara.id, booking_id: booking.id,
                             rating: rating, body: "Text", status: status)
    end

    show(slot)
    assert_equal [ 4 ], session_json["reviews"].map { _1["rating"] }

    show(slot, as_user: @sara)
    assert_response :ok
    assert_equal [], session_json["reviews"]
  end

  test "404 for another coach's session, another provider's and a bad id" do
    show(slot_for(@omar.id, at: 1.day.from_now), as_user: @sara)
    assert_response :not_found

    other = give_sports(Provider.create!(name: "Other", kind: "trainer", status: "approved"), "tennis")
    show(slot_for(nil, at: 1.day.from_now, provider: other, branch: Branch.create!(provider: other, name: "B", status: "active")))
    assert_response :not_found

    get "/provider/sessions/not-an-id", headers: headers_for(@owner), as: :json
    assert_response :not_found
  end

  # Quick book link M2, Task 3: each client says whether they bought through the place's booking link.
  test "each client says whether they came through the booking link" do
    slot = slot_for(nil, at: 1.day.from_now)
    mona = book(slot, name: "Mona Ali")
    subscribe(mona)
    Subscription.find(mona.reload.subscription_id).update!(source: "booking_link")
    subscribe(book(slot, name: "Sara Adel"))
    book(slot, name: "Nour Samy") # its subscription row is missing

    show(slot)

    rows = session_json["bookings"].index_by { _1["clientFirstName"] }
    assert_equal({ "Mona" => "booking_link", "Sara" => "app", "Nour" => "app" }, rows.transform_values { _1["source"] })
  end

  # The source rides on the subscriptions the page already reads: the same statements as before, whoever is booked.
  test "the session page sends the same number of statements as before the source was added" do
    slot = slot_for(nil, at: 1.day.from_now)
    3.times { |i| subscribe(book(slot, name: "Client#{i} X")) }
    Subscription.where(id: slot.bookings.select(:subscription_id)).limit(1).update_all(source: "booking_link")

    sent = trips { show(slot) }
    assert_response :ok
    assert_equal SESSION_PAGE_TRIPS, sent.size, sent.join("\n")
  end
end
