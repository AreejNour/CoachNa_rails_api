require "test_helper"

# GET /provider/sessions/history: every past or cancelled session that had a client, newest first, in pages.
class ProviderApp::SessionHistoryControllerTest < ActionDispatch::IntegrationTest
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @academy = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved")
    @main = Branch.create!(provider: @academy, name: "Main", status: "active")
    @zayed = Branch.create!(provider: @academy, name: "Zayed", status: "active")
    @owner = member("Owner", "+201012362099", is_owner: true)
    @sara = member("Sara", "+201012362001")
    @seq = 0
  end

  def member(name, phone, **more) = GymUser.create!(provider: @academy, name: name, phone: phone, password_hash: HASH, status: "active", **more)

  # A session that has started was marked finished (at its start): history lists finished or cancelled sessions.
  def slot(at, coach: nil, branch: @main, kind: "group", client: "Mona Ali", booking: {}, **more)
    finished = at <= Time.current ? { finished_at: at, finished_by: "coach" } : {}
    slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: branch, coach_id: coach&.id, kind: kind, starts_at: at,
                               ends_at: at + 1.hour, capacity: 10, **finished, **more)
    book(slot, client, **booking) if client
    slot
  end

  def book(slot, name, **more)
    @seq += 1
    client = Client.create!(phone: format("+2010997%05d", @seq), password_hash: HASH, full_name: name)
    Booking.create!(client: client, slot: slot, provider: @academy, subscription_id: SecureRandom.uuid, status: "booked", **more)
  end

  def history(query = {}, as_user: @owner)
    get "/provider/sessions/history", params: query, headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(as_user.id)}" }
  end

  def data = response.parsed_body["data"]
  def ids = data["sessions"].map { _1["slotId"] }

  test "past and cancelled sessions that had a client, newest first, however old" do
    old = slot(200.days.ago)
    recent = slot(1.day.ago)
    cancelled = slot(3.days.from_now, status: "cancelled", cancelled_at: Time.current)
    slot(2.days.from_now) # still ahead
    slot(2.days.ago, client: nil) # nobody was ever in it
    slot(2.days.ago, booking: { status: "cancelled" }) # a seat held and never paid for
    left = slot(4.days.ago, booking: { status: "cancelled", cancelled_by: "client", cancelled_at: 5.days.ago })

    history

    assert_response :ok
    assert_equal [ cancelled.id, recent.id, left.id, old.id ], ids
    assert_equal 4, data["total"]
    assert_nil data["nextBefore"]
  end

  test "goes on page by page without skipping or repeating, the same start included" do
    at = 3.days.ago.change(usec: 0)
    made = Array.new(5) { slot(at) }
    stub = ProviderApp::SessionHistory::PAGE_SIZE
    silence_warnings { ProviderApp::SessionHistory.const_set(:PAGE_SIZE, 2) }
    seen = []
    before = nil
    3.times do
      history({ before: before }.compact)
      seen += ids
      assert_equal 5, data["total"]
      before = data["nextBefore"]
    end
    assert_nil before
    assert_equal made.map(&:id).sort, seen.sort
  ensure
    silence_warnings { ProviderApp::SessionHistory.const_set(:PAGE_SIZE, stub) }
  end

  test "filters by coach, branch, sport, type and dates" do
    a = slot(2.days.ago, coach: @sara, sport_id: sport_id("swimming"))
    b = slot(3.days.ago, coach: @owner, branch: @zayed, kind: "private", sport_id: sport_id("fitness")) # the owner's own carry their id (A4)
    { { coachId: @sara.id } => [ a ], { coachId: @owner.id } => [ b ], { branchId: @zayed.id } => [ b ], { sport: "swimming" } => [ a ],
      { kind: "private" } => [ b ], { from: 60.hours.ago.iso8601 } => [ a ], { to: 60.hours.ago.iso8601 } => [ b ] }.each do |query, want|
      history(query)
      assert_equal want.map(&:id), ids, query.inspect
    end
  end

  test "done, moved and cancelled; a moved one that was held is both moved and done" do
    done = slot(2.days.ago)
    moved = slot(3.days.ago, rescheduled_at: 5.days.ago, rescheduled_from: 4.days.ago)
    cancelled = slot(4.days.ago, status: "cancelled", cancelled_at: 5.days.ago)
    left = slot(5.days.ago, booking: { status: "cancelled", cancelled_by: "client", cancelled_at: 6.days.ago })
    history({ status: "done" })
    assert_equal [ done.id, moved.id ], ids
    history({ status: "moved" })
    assert_equal [ moved.id ], ids
    history({ status: "cancelled" })
    assert_equal [ cancelled.id, left.id ], ids
  end

  test "searches clients, children and coaches, whatever the letters" do
    a = slot(2.days.ago, client: "أحمد علي")
    b = slot(3.days.ago, coach: @sara, client: "Mona Ali")
    history({ q: "احمد" })
    assert_equal [ a.id ], ids
    history({ q: "sar" })
    assert_equal [ b.id ], ids
    history({ q: "100%" })
    assert_equal [], ids
  end

  test "an academy coach sees only their own" do
    mine = slot(2.days.ago, coach: @sara)
    slot(2.days.ago)
    history(as_user: @sara)
    assert_equal [ mine.id ], ids
  end

  test "nonsense is a 400" do
    [ { status: "x" }, { kind: "x" }, { from: "x" }, { before: "x" } ].each do |query|
      history(query)
      assert_response :bad_request, query.inspect
    end
  end
end
