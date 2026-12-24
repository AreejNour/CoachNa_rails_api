require "test_helper"
require "support/trips"

# GET /provider/sessions: upcoming sessions that have clients booked, and who booked them.
class ProviderApp::BookedSessionsControllerTest < ActionDispatch::IntegrationTest
  include Trips

  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @academy = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved")
    @academy.sport_ids = [ sport_id("swimming") ]
    @branch = Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201012360099", password_hash: HASH,
                             is_owner: true, status: "active")
    @sara = GymUser.create!(provider: @academy, name: "Sara", phone: "+201012360001", password_hash: HASH, status: "active")
    @omar = GymUser.create!(provider: @academy, name: "Omar", phone: "+201012360002", password_hash: HASH, status: "active")
    @headers = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
    @phone_seq = 0
  end

  def data = response.parsed_body["data"]
  def sessions = data["sessions"]

  def slot_for(coach_id, at:, provider: @academy, branch: @branch)
    SessionSlot.create!(sport_id: sport_id("swimming"), provider: provider, branch: branch, coach_id: coach_id, kind: "private",
                        starts_at: at, ends_at: at + 1.hour, capacity: 2)
  end

  def book(slot, name:, status: "booked", party: 1)
    @phone_seq += 1
    client = Client.create!(phone: format("+2010999%05d", @phone_seq), password_hash: HASH, full_name: name)
    Booking.create!(client: client, slot: slot, provider: slot.provider, subscription_id: SecureRandom.uuid,
                    party_size: party, status: status)
  end

  test "owner sees booked upcoming sessions with first names, oldest first" do
    later = slot_for(nil, at: 3.days.from_now)
    sooner = slot_for(nil, at: 1.day.from_now)
    slot_for(nil, at: 2.days.from_now)
    book(later, name: "Layla Hassan")
    book(sooner, name: "Nour Ali")

    get "/provider/sessions", headers: @headers, as: :json

    assert_response :ok
    assert_equal [ sooner.id, later.id ], sessions.map { _1["slotId"] }
    assert_equal "Nour", sessions.first["bookings"].first["clientFirstName"]
    assert_equal %w[slotId startsAt endsAt past kind status closed audience wholePlace covered sport capacity memberSeats bookedCount branch coach coachToBeChosen cancelledAt cancelReason rescheduledFrom rescheduleNote coachChangedFrom coachChangeNote cancelledByAdmin rescheduledByAdmin coachChangedByAdmin finished finishedAt finishedBy decided openTime place decidedAt decidedBy setId setPlace clientCancels leftClients switchedClients bookings], sessions.first.keys
  end

  test "booking items carry the client's coming answer or null" do
    s = slot_for(nil, at: 1.day.from_now)
    book(s, name: "Nour Ali").update!(coming: "no", coming_answered_at: Time.current)
    book(s, name: "Layla Hassan")

    get "/provider/sessions", headers: @headers, as: :json

    assert_equal [ "no", nil ], sessions.first["bookings"].map { _1["coming"] }
  end

  test "session items carry the slot's audience" do
    s = slot_for(nil, at: 1.day.from_now)
    s.update!(audience: "kids")
    book(s, name: "Nour Ali")

    get "/provider/sessions", headers: @headers, as: :json

    assert_equal "kids", sessions.first["audience"]
  end

  test "cancelled bookings are not who-booked" do
    only_cancelled = slot_for(nil, at: 1.day.from_now)
    mixed = slot_for(nil, at: 2.days.from_now)
    book(only_cancelled, name: "Nour Ali", status: "cancelled")
    book(mixed, name: "Layla Hassan")
    book(mixed, name: "Omar Said", status: "cancelled")

    get "/provider/sessions", headers: @headers, as: :json

    assert_equal [ mixed.id ], sessions.map { _1["slotId"] }
    assert_equal 1, sessions.first["bookings"].size
  end

  test "recent past sessions show with their marks; older than 7 days are excluded" do
    recent = slot_for(nil, at: 2.days.ago)
    attended = book(recent, name: "Nour Ali")
    attended.update!(attendance: "attended", attendance_marked_at: 1.day.ago)
    book(recent, name: "Layla Hassan")
    upcoming = slot_for(nil, at: 1.day.from_now)
    book(upcoming, name: "Omar Said")
    book(slot_for(nil, at: 8.days.ago), name: "Old Timer")

    get "/provider/sessions", headers: @headers, as: :json

    assert_equal [ recent.id, upcoming.id ], sessions.map { _1["slotId"] }
    assert_equal [ true, false ], sessions.map { _1["past"] }
    assert_equal [ "attended", nil ], sessions.first["bookings"].map { _1["attendance"] }
    assert_equal [ nil ], sessions.last["bookings"].map { _1["attendance"] }
  end

  test "a range of dates: past and future, its end left out" do
    from = Time.utc(2026, 11, 28, 22)
    old = slot_for(nil, at: from)
    book(old, name: "Nour Ali")
    book(slot_for(nil, at: from - 1.second), name: "Too Early")
    book(slot_for(nil, at: from + 35.days), name: "Too Late")
    last = slot_for(nil, at: from + 35.days - 1.second)
    book(last, name: "Layla Hassan")

    get "/provider/sessions?from=#{from.iso8601}&to=#{(from + 35.days).iso8601}", headers: @headers, as: :json

    assert_response :ok
    assert_equal [ old.id, last.id ], sessions.map { _1["slotId"] }
  end

  test "a range that makes no sense, or longer than a month's page, is a 400" do
    [ "from=2026-12-01T00:00:00Z", "from=x&to=y", "from=2026-12-02T00:00:00Z&to=2026-12-01T00:00:00Z",
      "from=2026-12-01T00:00:00Z&to=2027-02-01T00:00:00Z" ].each do |query|
      get "/provider/sessions?#{query}", headers: @headers, as: :json
      assert_response :bad_request, query
    end
  end

  test "beyond-window slots are excluded" do
    far = slot_for(nil, at: 20.days.from_now)
    book(far, name: "Layla Hassan")

    get "/provider/sessions", headers: @headers, as: :json
    assert_empty sessions

    get "/provider/sessions?days=30", headers: @headers, as: :json
    assert_equal [ far.id ], sessions.map { _1["slotId"] }

    get "/provider/sessions?days=500", headers: @headers, as: :json
    assert_equal [ far.id ], sessions.map { _1["slotId"] }

    get "/provider/sessions?days=0", headers: @headers, as: :json
    assert_empty sessions
  end

  test "days is clamped to 1..60" do
    in_12_hours = slot_for(nil, at: 12.hours.from_now)
    in_two_days = slot_for(nil, at: 2.days.from_now)
    in_50_days = slot_for(nil, at: 50.days.from_now)
    in_70_days = slot_for(nil, at: 70.days.from_now)
    [ in_12_hours, in_two_days, in_50_days, in_70_days ].each { book(_1, name: "Nour Ali") }

    get "/provider/sessions?days=500", headers: @headers, as: :json
    assert_equal [ in_12_hours.id, in_two_days.id, in_50_days.id ], sessions.map { _1["slotId"] }

    get "/provider/sessions?days=0", headers: @headers, as: :json
    assert_equal [ in_12_hours.id ], sessions.map { _1["slotId"] }
  end

  # A4: the owner's own sessions at an academy carry the owner's id.
  test "owner's own slot shows the owner as coach" do
    book(slot_for(@owner.id, at: 1.day.from_now), name: "Nour Ali")

    get "/provider/sessions", headers: @headers, as: :json

    assert_equal({ "id" => @owner.id, "name" => "Owner", "removed" => false }, sessions.first["coach"])
  end

  test "coachId filters; owner id matches the owner's own slots" do
    for_sara = slot_for(@sara.id, at: 1.day.from_now)
    for_omar = slot_for(@omar.id, at: 2.days.from_now)
    for_owner = slot_for(@owner.id, at: 3.days.from_now)
    [ for_sara, for_omar, for_owner ].each { book(_1, name: "Nour Ali") }

    get "/provider/sessions?coachId=#{@sara.id}", headers: @headers, as: :json
    assert_equal [ for_sara.id ], sessions.map { _1["slotId"] }

    get "/provider/sessions?coachId=#{@owner.id}", headers: @headers, as: :json
    assert_equal [ for_owner.id ], sessions.map { _1["slotId"] }

    get "/provider/sessions?coachId=#{SecureRandom.uuid}", headers: @headers, as: :json
    assert_response :ok
    assert_empty sessions
  end

  test "removed coach's booked slot stays, flagged" do
    slot = slot_for(@sara.id, at: 1.day.from_now)
    book(slot, name: "Nour Ali")
    @sara.update!(status: "removed")

    get "/provider/sessions", headers: @headers, as: :json

    assert_equal [ slot.id ], sessions.map { _1["slotId"] }
    assert_equal true, sessions.first["coach"]["removed"]
  end

  test "another provider's bookings never appear" do
    other = Provider.create!(name: "Other Academy", kind: "academy", status: "approved")
    other.sport_ids = [ sport_id("swimming") ]
    other_branch = Branch.create!(provider: other, name: "Other", status: "active")
    book(slot_for(nil, at: 1.day.from_now, provider: other, branch: other_branch), name: "Nour Ali")

    get "/provider/sessions", headers: @headers, as: :json

    assert_response :ok
    assert_empty sessions
  end

  test "a closed session its last client left is not listed as an open time" do
    gone = slot_for(nil, at: 1.day.from_now)
    kept = slot_for(nil, at: 2.days.from_now)
    book(gone, name: "Nour Ali", status: "cancelled").update!(cancelled_by: "client", cancelled_at: Time.current)
    book(kept, name: "Layla Hassan")
    gone.update!(closed_at: Time.current, booked_count: 0)
    kept.update!(closed_at: Time.current, booked_count: 1)

    get "/provider/sessions", headers: @headers, as: :json

    assert_equal [ [ gone.id, "cancelled", "Nour" ], [ kept.id, "open", nil ] ],
                 sessions.map { [ _1["slotId"], _1["status"], _1["clientCancels"].dig(0, "clientFirstName") ] }
  end

  test "four trips with signing in, for one session and for a hundred" do
    ask = -> { trips { get "/provider/sessions?days=60", headers: @headers, as: :json }.size }
    book(slot_for(nil, at: 1.day.from_now), name: "Nour Ali")
    assert_operator ask.call, :<=, 4
    99.times { |i| book(slot_for(@sara.id, at: (i + 2).hours.from_now), name: "Client #{i}") }
    assert_operator ask.call, :<=, 4
    assert_equal 100, sessions.size
  end

  test "each session's sport as its key, with the list's own queries" do
    padel = slot_for(nil, at: 1.day.from_now).tap { _1.update!(sport_id: sport_id("padel")) }
    swim = slot_for(nil, at: 2.days.from_now)
    [ padel, swim ].each { book(_1, name: "Nour Ali") }
    get "/provider/sessions", headers: @headers, as: :json
    assert_equal [ [ padel.id, "padel" ], [ swim.id, "swimming" ] ], sessions.map { _1.values_at("slotId", "sport") }
  end

  test "history filters by a sport's key; an unknown key is a 400" do
    past = slot_for(nil, at: 2.hours.ago).tap { _1.update!(sport_id: sport_id("padel"), finished_at: 1.hour.ago) }
    other = slot_for(nil, at: 3.hours.ago).tap { _1.update!(finished_at: 1.hour.ago) }
    [ past, other ].each { book(_1, name: "Nour Ali") }
    get "/provider/sessions/history?sport=padel", headers: @headers, as: :json
    assert_response :ok
    assert_equal [ [ past.id, "padel" ] ], data["sessions"].map { _1.values_at("slotId", "sport") }
    get "/provider/sessions/history?sport=chess", headers: @headers, as: :json
    assert_response :bad_request
  end

  test "an academy coach gets their own sessions, whoever they ask for" do
    mine = slot_for(@sara.id, at: 1.day.from_now)
    [ mine, slot_for(@omar.id, at: 1.day.from_now), slot_for(nil, at: 1.day.from_now) ].each { book(_1, name: "Nour Ali") }
    headers = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@sara.id)}" }
    [ "", "?coachId=#{@omar.id}", "?coachId=#{@owner.id}" ].each do |query|
      get "/provider/sessions#{query}", headers: headers, as: :json
      assert_equal [ mine.id ], sessions.map { _1["slotId"] }, query
    end
  end
end
