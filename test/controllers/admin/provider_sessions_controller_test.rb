require "test_helper"
require "support/give_session"

class Admin::ProviderSessionsControllerTest < ActionDispatch::IntegrationTest
  include ChangesSessions

  ZONE = ProviderApp::ScheduleTime::ZONE

  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    @private = create_provider("Hana Coach")
    @p_branch = @private.branches.sole
    @academy = create_provider("Stars Academy", kind: "academy", sports: %w[yoga])
    @a_branch = @academy.branches.sole
    @owner = @academy.gym_users.owner.sole
    @sara = ProviderApp::AcademyCoaches.add!(@academy, name: "Sara", phone: "+201011112222", sports: %w[yoga], branch_ids: nil, details: { gender: "female" }).tap { _1.update!(approval_status: "approved") }
  end

  def sign_in
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  @@seq = 0
  def create_provider(name, kind: "trainer", sports: [ "padel" ])
    @@seq += 1
    Admin::ProviderCreation.call(admin: @admin, params: {
      kind: kind, name: name, owner_name: name, phone: format("10%08d", @@seq), country: "EG", sports: sports,
      branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }, commission: "15", owner_sports: [ "yoga" ]
    })
  end

  def make_slot(provider, branch, starts_at, coach: nil, **attrs)
    SessionSlot.create!({ sport_id: provider.sport_ids.first, provider: provider, branch: branch, coach_id: coach&.id, kind: "private", capacity: 1,
                          starts_at: starts_at, ends_at: starts_at + 1.hour }.merge(attrs))
  end

  def book(slot, name = "Mona Ali")
    @n = (@n || 0) + 1
    client = Client.create!(phone: format("+2010888%05d", @n), password_hash: "x", full_name: name)
    slot.update!(booked_count: slot.bookings.count + 1)
    Booking.create!(client: client, slot: slot, provider: slot.provider, subscription_id: SecureRandom.uuid, party_size: 1, status: "booked")
  end

  def future(days, hour = 10) = (Time.current + days.days).in_time_zone(ZONE).change(hour: hour, min: 0).utc

  def client_pushes = OutboxMessage.where(kind: "push").select { _1.payload.dig("recipient", "type") == "client" }
  # A session added: clients are told through Notify (Task 12b).
  def told_clients(type) = OutboxMessage.where(kind: "notify").map(&:payload).select { _1["type"] == type && _1.dig("to", "type") == "client" }

  test "every page requires login" do
    slot = make_slot(@private, @p_branch, future(3))
    get admin_provider_sessions_path(@private)
    assert_redirected_to admin_login_path
    get admin_provider_session_time_path(@private, slot.id)
    assert_redirected_to admin_login_path
    post admin_provider_session_cancel_path(@private, slot.id)
    assert_redirected_to admin_login_path
    assert_equal "open", slot.reload.status
  end

  test "index lists upcoming sessions with clients and recent with range" do
    up = make_slot(@private, @p_branch, future(3)); book(up, "Mona Ali")
    old = make_slot(@private, @p_branch, future(-2)); book(old, "Omar Hassan")
    sign_in
    get admin_provider_sessions_path(@private)
    assert_response :success
    assert_includes response.body, "Mona"
    assert_not_includes response.body, "Omar"
    assert_includes response.body, "0 coming"
    assert_includes response.body, admin_provider_session_cancel_path(@private, up.id)
    assert_select "nav.prov-tabs a.on[aria-current=page]", text: "Sessions"
    get admin_provider_session_path(@private, up.id)
    assert_select "nav.prov-tabs a.on", text: "Sessions"
    assert_select ".prov-head h1", "Session"
    get admin_provider_sessions_path(@private, range: "recent")
    assert_includes response.body, "Omar"
    assert_not_includes response.body, "Mona"
    assert_not_includes response.body, admin_provider_session_cancel_path(@private, old.id)
  end

  test "index shows coming and can't counts" do
    slot = make_slot(@private, @p_branch, future(3))
    book(slot, "Mona Ali").update!(coming: "yes")
    book(slot, "Omar Hassan").update!(coming: "no")
    sign_in
    get admin_provider_sessions_path(@private)
    assert_includes response.body, "1 coming · 1 can't"
  end

  test "index filters by coach and offers change coach only for academies" do
    a = make_slot(@academy, @a_branch, future(3), coach: @sara); book(a, "Mona Ali")
    b = make_slot(@academy, @a_branch, future(4)); book(b, "Layla Said")
    sign_in
    get admin_provider_sessions_path(@academy, coach: @sara.id)
    assert_includes response.body, "Mona"
    assert_not_includes response.body, "Layla"
    assert_includes response.body, admin_provider_session_coach_path(@academy, a.id)
    p = make_slot(@private, @p_branch, future(3)); book(p)
    get admin_provider_sessions_path(@private)
    assert_not_includes response.body, admin_provider_session_coach_path(@private, p.id)
  end

  test "index shows who moved, changed and cancelled" do
    s = make_slot(@academy, @a_branch, future(3), coach: @sara, rescheduled_from: future(2), rescheduled_by_admin: true,
                  coach_changed_from_name: "Nour", coach_changed_by_admin: false)
    book(s)
    c = make_slot(@academy, @a_branch, future(5), status: "cancelled", cancelled_by_admin: true); book(c)
    sign_in
    get admin_provider_sessions_path(@academy)
    assert_includes response.body, "Moved from"
    assert_includes response.body, "by admin"
    assert_includes response.body, "Coach changed from Nour by coach"
    assert_includes response.body, "Cancelled by admin"
  end

  def client_cancelled(slot, by: "client")
    book(slot).update!(status: "cancelled", cancelled_by: by, cancelled_at: Time.current)
    slot.update!(booked_count: 0)
  end

  test "index labels a slot closed after a client cancel as Cancelled by client, not as a staff cancel" do
    closed = make_slot(@academy, @a_branch, future(3), status: "cancelled", cancelled_at: Time.current)
    client_cancelled(closed)
    open_empty = make_slot(@academy, @a_branch, future(4))
    client_cancelled(open_empty)
    sign_in
    get admin_provider_sessions_path(@academy)
    assert_response :success
    assert_includes response.body, "Cancelled by client"
    assert_not_includes response.body, "Cancelled by coach"
    assert_not_includes response.body, "Cancelled by admin"
    # a client cancel is visible to the admin even though the slot is still open and bookable
    assert_includes response.body, admin_provider_session_path(@academy, open_empty.id)
    row = Nokogiri::HTML(response.body).css("tr").find { _1.at_css("a[href='#{admin_provider_session_path(@academy, open_empty.id)}']") }
    assert_includes row.text, "Open"
    assert_includes row.text.squish, "Mona: Cancelled by client"
  end

  test "an open slot shows each client cancel with its request outcome" do
    slot = make_slot(@academy, @a_branch, future(4))
    waiting = book(slot, "Mona Ali"); declined = book(slot, "Layla Hassan"); moved = book(slot, "Sara Nabil"); lapsed = book(slot, "Dina Said")
    [ waiting, declined, moved, lapsed ].each { _1.update!(status: "cancelled", cancelled_by: "client", cancelled_at: Time.current) }
    slot.update!(booked_count: 0)
    mk = lambda do |b, status, at|
      SessionReplacementRequest.create!(booking_id: b.id, provider_id: @academy.id, client_id: b.client_id, requested_by_type: "client",
                                        requested_by_id: b.client_id, starts_at: at, ends_at: at + 1.hour, status: status, early: true, cancel_kind: "client")
    end
    mk.(waiting, "pending", future(6)); mk.(declined, "declined", future(6)); mk.(moved, "accepted", future(7)); mk.(lapsed, "pending", 10.minutes.from_now)
    sign_in
    get admin_provider_sessions_path(@academy)
    text = Nokogiri::HTML(response.body).css("tr").map { _1.text.squish }.find { _1.include?("Mona") }
    assert_includes text, "Mona: Cancelled by client, waiting"
    assert_includes text, "Layla: Cancelled by client, declined"
    assert_includes text, "Sara: Cancelled by client, moved to"
    assert_includes text, "Dina: Cancelled by client, expired"
  end

  test "an earlier client cancel does not turn a later staff cancel into Cancelled by client" do
    a = make_slot(@academy, @a_branch, future(3)) # (A) client cancels early, then the owner cancels the empty slot
    client_cancelled(a)
    cancel_session(@academy, a, by: @owner)
    b = make_slot(@academy, @a_branch, future(5), coach: @sara) # (B) client cancels, another books, then the coach side cancels
    client_cancelled(b)
    book(b, "Layla Hassan")
    cancel_session(@academy, b, by: @owner, leaving: true)
    sign_in
    get admin_provider_sessions_path(@academy)
    rows = Nokogiri::HTML(response.body).css("tr").map { _1.text.squish }
    row_a = rows.find { _1.include?(future(3).in_time_zone(ZONE).strftime("%a %-d %b")) }
    row_b = rows.find { _1.include?(future(5).in_time_zone(ZONE).strftime("%a %-d %b")) }
    [ row_a, row_b ].each do |r|
      assert_includes r, "Cancelled by coach"
      assert_not_includes r, "Cancelled by client"
    end
    assert_includes row_b, "Layla"
    assert_not_includes row_b, "Mona"
  end

  test "a staff cancel with a proposal still reads Cancelled by coach" do
    slot = make_slot(@academy, @a_branch, future(3), status: "cancelled", cancelled_at: Time.current)
    client_cancelled(slot, by: "staff")
    sign_in
    get admin_provider_sessions_path(@academy)
    assert_includes response.body, "Cancelled by coach"
    assert_not_includes response.body, "Cancelled by client"
  end

  test "forms render for an upcoming open slot and 404 for another provider's slot" do
    mine = make_slot(@academy, @a_branch, future(3), coach: @sara)
    theirs = make_slot(@private, @p_branch, future(3))
    sign_in
    get admin_provider_session_time_path(@academy, mine.id)
    assert_response :success
    get admin_provider_session_coach_path(@academy, mine.id)
    assert_response :success
    get admin_provider_session_cancel_path(@academy, mine.id)
    assert_response :success
    get admin_provider_session_time_path(@academy, theirs.id)
    assert_response :not_found
    get admin_provider_session_coach_path(@academy, theirs.id)
    assert_response :not_found
    post admin_provider_session_cancel_path(@academy, theirs.id)
    assert_response :not_found
    assert_equal "open", theirs.reload.status
  end

  test "forms for a started or cancelled session go back to the list" do
    started = make_slot(@private, @p_branch, Time.current - 1.hour)
    cancelled = make_slot(@private, @p_branch, future(3), status: "cancelled")
    sign_in
    get admin_provider_session_cancel_path(@private, started.id)
    assert_redirected_to admin_provider_sessions_path(@private)
    post admin_provider_session_cancel_path(@private, cancelled.id)
    assert_redirected_to admin_provider_sessions_path(@private)
  end

  test "a session with clients booked can be cancelled: the page offers Cancel, a new time and another coach" do
    slot = make_slot(@academy, @a_branch, future(3), coach: @sara); book(slot)
    sign_in
    get admin_provider_session_cancel_path(@academy, slot.id)
    assert_response :success
    assert_select "button.danger", text: /Cancel session/, count: 1
    assert_includes response.body, admin_provider_session_time_path(@academy, slot.id)
    assert_includes response.body, admin_provider_session_coach_path(@academy, slot.id)
    post admin_provider_session_cancel_path(@academy, slot.id), params: { session: { reason: "Pool closed" } }
    assert_redirected_to admin_provider_sessions_path(@academy)
    assert_equal "Session cancelled. 1 client notified.", flash[:notice]
    assert_equal "cancelled", slot.reload.status
  end

  test "cancel succeeds when nobody is booked and records the admin" do
    slot = make_slot(@private, @p_branch, future(3))
    sign_in
    post admin_provider_session_cancel_path(@private, slot.id), params: { session: { reason: "Coach unwell" } }
    assert_redirected_to admin_provider_sessions_path(@private)
    assert_equal "Session cancelled. No clients were booked.", flash[:notice]
    slot.reload
    assert_equal "cancelled", slot.status
    assert slot.cancelled_by_admin
    assert_equal "Coach unwell", slot.cancel_reason
  end

  test "cancel with a too long reason re-renders the form" do
    slot = make_slot(@private, @p_branch, future(3))
    sign_in
    post admin_provider_session_cancel_path(@private, slot.id), params: { session: { reason: "x" * 301 } }
    assert_response :unprocessable_entity
    assert_includes response.body, "The reason is too long"
    assert_equal "open", slot.reload.status
  end

  test "change time succeeds from a Cairo date and time" do
    slot = make_slot(@private, @p_branch, future(3)); book(slot)
    target = future(5, 17)
    date = target.in_time_zone(ZONE).strftime("%Y-%m-%d")
    sign_in
    post admin_provider_session_time_path(@private, slot.id), params: { session: { date: date, time: "17:30", note: "Studio closed" } }
    assert_redirected_to admin_provider_sessions_path(@private)
    assert_equal "Session moved. 1 client notified.", flash[:notice]
    slot.reload
    assert_equal ZONE.parse("#{date} 17:30"), slot.starts_at
    assert_equal ZONE.parse("#{date} 18:30"), slot.ends_at
    assert slot.rescheduled_by_admin
    assert_equal [ "session.rescheduled.client" ], OutboxMessage.where(kind: "notify").map(&:payload).select { _1.dig("to", "type") == "client" && _1.dig("refs", "slotId") == slot.id }.pluck("type")
  end

  test "change time says who can't come first, then moves with another coach" do
    slot = make_slot(@academy, @a_branch, future(3), coach: @sara)
    mona = book(slot)
    book(slot, "Dina Fawzy")
    other = make_slot(@private, @p_branch, future(5, 17))
    Booking.create!(client: mona.client, slot: other, provider: @private, subscription_id: SecureRandom.uuid, party_size: 1, status: "booked")
    form = { date: future(5).in_time_zone(ZONE).strftime("%Y-%m-%d"), time: "17:00", coach_id: @owner.id, branch_id: @a_branch.id }
    sign_in
    post admin_provider_session_time_path(@academy, slot.id), params: { session: form }
    assert_response :unprocessable_entity
    assert_includes response.body, "Move it anyway"
    assert_equal future(3), slot.reload.starts_at
    confirm = css_select("input[name='session[confirm]']").first["value"]

    # agreed to another time: asked again
    post admin_provider_session_time_path(@academy, slot.id), params: { session: form.merge(time: "17:30", confirm: confirm) }
    assert_response :unprocessable_entity

    post admin_provider_session_time_path(@academy, slot.id), params: { session: form.merge(confirm: confirm) }
    assert_redirected_to admin_provider_sessions_path(@academy)
    assert_equal "Session moved. 2 clients notified. 1 can't come then and was asked to choose another time.", flash[:notice]
    assert_equal [ future(5, 17), @owner.id ], [ slot.reload.starts_at, slot.coach_id ] # the owner's id at an academy (A4)
    assert_equal "cancelled", mona.reload.status
    get admin_provider_sessions_path(@academy)
    assert_includes response.body, "Mona can&#39;t come then: choosing a time"
  end

  test "change time errors re-render with a message" do
    slot = make_slot(@private, @p_branch, future(3))
    other = make_slot(@private, @p_branch, future(5, 17), kind: "group")
    date = other.starts_at.in_time_zone(ZONE).strftime("%Y-%m-%d")
    sign_in
    post admin_provider_session_time_path(@private, slot.id), params: { session: { date: date, time: "17:00" } }
    assert_response :unprocessable_entity
    assert_includes response.body, "Hana Coach is busy then: session at"
    post admin_provider_session_time_path(@private, slot.id), params: { session: { date: "nonsense", time: "17:00" } }
    assert_response :unprocessable_entity
    assert_includes response.body, "Pick a different time"
    post admin_provider_session_time_path(@private, slot.id), params: { session: { date: date, time: "09:00", note: "x" * 301 } }
    assert_response :unprocessable_entity
    assert_includes response.body, "The note is too long"
    post admin_provider_session_time_path(@private, slot.id), params: { session: { date: 2.days.ago.to_date.to_s, time: "09:00" } }
    assert_response :unprocessable_entity
    assert_includes response.body, "Pick a different time"
    assert_equal future(3), slot.reload.starts_at
  end

  test "change time lists the coach's other sessions" do
    slot = make_slot(@private, @p_branch, future(3))
    make_slot(@private, @p_branch, future(6, 14), kind: "group")
    sign_in
    get admin_provider_session_time_path(@private, slot.id)
    assert_includes response.body, "other open sessions"
    assert_includes response.body, "14:00"
  end

  test "change coach succeeds and busy candidates are disabled" do
    slot = make_slot(@academy, @a_branch, future(3), coach: @sara); book(slot)
    sign_in
    get admin_provider_session_coach_path(@academy, slot.id)
    assert_response :success
    assert_includes response.body, @owner.name
    post admin_provider_session_coach_path(@academy, slot.id), params: { session: { coach_id: @owner.id, note: "Swap" } }
    assert_redirected_to admin_provider_sessions_path(@academy)
    assert_equal "Coach changed. 1 client notified.", flash[:notice]
    assert slot.reload.coach_changed_by_admin
    assert_equal @owner.id, slot.coach_id # the owner's id at an academy (A4)
    assert_equal "Sara", slot.coach_changed_from_name
  end

  test "change coach errors re-render" do
    slot = make_slot(@academy, @a_branch, future(3), coach: @sara)
    make_slot(@academy, @a_branch, slot.starts_at, coach: @owner, kind: "group") # the owner's own carry their id (A4)
    sign_in
    post admin_provider_session_coach_path(@academy, slot.id), params: { session: { coach_id: @owner.id } }
    assert_response :unprocessable_entity
    assert_includes response.body, "is busy then: session at"
    assert_includes response.body, "disabled"
    post admin_provider_session_coach_path(@academy, slot.id), params: { session: { coach_id: SecureRandom.uuid } }
    assert_response :unprocessable_entity
    assert_includes response.body, "Choose one of the listed coaches"
    assert_equal @sara.id, slot.reload.coach_id
  end

  test "a private coach has no change coach" do
    slot = make_slot(@private, @p_branch, future(3))
    sign_in
    get admin_provider_session_coach_path(@private, slot.id)
    assert_response :not_found
    post admin_provider_session_coach_path(@private, slot.id), params: { session: { coach_id: "x" } }
    assert_response :not_found
  end

  def pending_outbox = OutboxMessage.count

  test "session page lists clients with their answers and marks attendance after the start" do
    slot = make_slot(@private, @p_branch, future(-1))
    a = book(slot, "Mona Ali")
    b = book(slot, "Omar Hassan")
    b.update!(coming: "no")
    sign_in
    get admin_provider_session_path(@private, slot.id)
    assert_response :success
    assert_includes response.body, "Mona"
    assert_includes response.body, "Can't make it"
    assert_includes response.body, admin_provider_session_attendance_path(@private, slot.id, a.id)

    before = pending_outbox
    post admin_provider_session_attendance_path(@private, slot.id, a.id), params: { attendance: "attended" }
    assert_redirected_to admin_provider_session_path(@private, slot.id)
    a.reload
    assert_equal "attended", a.attendance
    assert a.attendance_marked_by_admin
    assert a.attendance_marked_at
    assert_equal before, pending_outbox

    post admin_provider_session_attendance_path(@private, slot.id, a.id), params: { attendance: "missed" }
    assert_equal "missed", a.reload.attendance
    get admin_provider_session_path(@private, slot.id)
    assert_includes response.body, "Marked by admin"
    assert_includes response.body, "Set by admin"
  end

  test "attendance can't be marked before the start, on a cancelled slot or for a non-booked booking" do
    upcoming = make_slot(@private, @p_branch, future(3))
    u = book(upcoming)
    cancelled = make_slot(@private, @p_branch, future(-1), status: "cancelled")
    c = book(cancelled)
    past = make_slot(@private, @p_branch, future(-1, 12))
    p_booking = book(past)
    p_booking.update!(status: "cancelled")
    sign_in
    get admin_provider_session_path(@private, upcoming.id)
    assert_response :success
    assert_not_includes response.body, admin_provider_session_attendance_path(@private, upcoming.id, u.id)
    [ [ upcoming, u ], [ cancelled, c ], [ past, p_booking ] ].each do |slot, booking|
      post admin_provider_session_attendance_path(@private, slot.id, booking.id), params: { attendance: "attended" }
      assert_redirected_to admin_provider_session_path(@private, slot.id)
      assert flash[:alert].present?
      assert_nil booking.reload.attendance
      assert_not booking.attendance_marked_by_admin
    end
  end

  test "attendance of another provider's booking is a 404 and a bad value is refused" do
    slot = make_slot(@private, @p_branch, future(-1))
    other = make_slot(@academy, @a_branch, future(-1))
    foreign = book(other)
    mine = book(slot)
    sign_in
    post admin_provider_session_attendance_path(@private, slot.id, foreign.id), params: { attendance: "attended" }
    assert_response :not_found
    post admin_provider_session_attendance_path(@private, slot.id, mine.id), params: { attendance: "late" }
    assert_nil mine.reload.attendance
  end

  test "return_to is followed only inside /admin" do
    slot = make_slot(@academy, @a_branch, future(3), coach: @sara)
    book(slot)
    sign_in
    get admin_provider_session_coach_path(@academy, slot.id, return_to: "/admin/somewhere")
    assert_includes response.body, 'name="return_to" value="/admin/somewhere"'
    post admin_provider_session_coach_path(@academy, slot.id), params: { return_to: "https://evil.example/x", session: { coach_id: @owner.id } }
    assert_redirected_to admin_provider_sessions_path(@academy)

    slot2 = make_slot(@academy, @a_branch, future(4), coach: @sara)
    post admin_provider_session_cancel_path(@academy, slot2.id), params: { return_to: "/admin/providers/x/coaches/y/reassign" }
    assert_redirected_to "/admin/providers/x/coaches/y/reassign"

    slot3 = make_slot(@academy, @a_branch, future(5), coach: @sara)
    post admin_provider_session_cancel_path(@academy, slot3.id), params: { return_to: "//evil.example" }
    assert_redirected_to admin_provider_sessions_path(@academy)
  end

  test "deactivated provider: index, session page and cancel work; time and coach are blocked" do
    slot = make_slot(@academy, @a_branch, future(3), coach: @sara)
    book(slot)
    @academy.update!(status: "deactivated")
    sign_in
    get admin_provider_sessions_path(@academy)
    assert_response :success
    assert_not_includes response.body, admin_provider_session_time_path(@academy, slot.id)
    assert_includes response.body, admin_provider_session_cancel_path(@academy, slot.id)
    get admin_provider_session_path(@academy, slot.id)
    assert_response :success

    [ -> { get admin_provider_session_time_path(@academy, slot.id) },
      -> { post admin_provider_session_time_path(@academy, slot.id), params: { session: { date: "2030-01-01", time: "10:00" } } },
      -> { get admin_provider_session_coach_path(@academy, slot.id) },
      -> { post admin_provider_session_coach_path(@academy, slot.id), params: { session: { coach_id: @owner.id } } } ].each do |req|
      req.call
      assert_redirected_to admin_provider_sessions_path(@academy)
      assert_equal "This provider is deactivated: sessions can only be cancelled.", flash[:alert]
    end
    assert_equal @sara.id, slot.reload.coach_id

    post admin_provider_session_cancel_path(@academy, slot.id), params: { session: { reason: "closing" } }
    assert_equal "cancelled", slot.reload.status
  end

  test "rejected provider stays blocked" do
    slot = make_slot(@private, @p_branch, future(3))
    @private.update!(status: "rejected")
    sign_in
    get admin_provider_sessions_path(@private)
    assert_redirected_to admin_provider_path(@private)
    get admin_provider_session_path(@private, slot.id)
    assert_redirected_to admin_provider_path(@private)
  end

  # ---- add a session ----

  def sub_for(provider, kind, name: "Mona Ali", used: 0)
    @m = (@m || 0) + 1
    client = Client.create!(phone: format("+2010999%05d", @m), password_hash: "x", full_name: name)
    pkg = ProviderPackage.create!(sport_id: provider.sport_ids.first, provider: provider, name: "#{kind} pack", duration_days: 30, price_piastres: 80_000,
                                  session_count: 8, booking_type: kind)
    Subscription.create!(client: client, coach: nil, partner_type: "training", provider_id: provider.id, provider_package_id: pkg.id, sport_id: pkg.sport_id,
                         status: "active", price_piastres: 80_000, commission_percent: 10, commission_piastres: 8_000,
                         starts_at: 10.days.ago, ends_at: 30.days.from_now, sessions_total: 8, sessions_used: used)
    client
  end

  def add_params(provider, branch, day, **o)
    { session: { branch_id: branch.id, coach_id: "", kind: "group", date: day.in_time_zone(ZONE).strftime("%Y-%m-%d"),
                 start: "18:00", end: "19:00", capacity: "10", audience: "mixed", client_id: "" }.merge(o) }
  end

  test "admin adds a group session and sees the clients-told notice" do
    sign_in
    sub_for(@academy, "group")
    sub_for(@academy, "group", name: "Nour")
    OutboxMessage.delete_all
    assert_difference -> { @academy.session_slots.count }, 1 do
      post admin_provider_sessions_path(@academy), params: add_params(@academy, @a_branch, future(4), coach_id: @sara.id)
    end
    slot = @academy.session_slots.order(:created_at).last
    assert_redirected_to admin_provider_session_path(@academy, slot.id)
    assert_equal "Session added. 2 clients told.", flash[:notice]
    assert_equal [ "group", 10, @sara.id ], [ slot.kind, slot.capacity, slot.coach_id ]
    assert_equal 18, slot.starts_at.in_time_zone(ZONE).hour
    assert_equal 2, told_clients("session.new.client").size
  end

  test "admin books a private session for a client" do
    sign_in
    client = sub_for(@private, "private", name: "Mona Ali")
    OutboxMessage.delete_all
    post admin_provider_sessions_path(@private), params: add_params(@private, @p_branch, future(4), kind: "private", capacity: "", client_id: client.id)
    slot = @private.session_slots.order(:created_at).last
    assert_redirected_to admin_provider_session_path(@private, slot.id)
    assert_equal "Session added and booked for Mona Ali.", flash[:notice]
    assert_equal [ "private", 1, 1 ], [ slot.kind, slot.capacity, slot.booked_count ]
    assert_nil slot.coach_id
    assert_equal [ client.id ], told_clients("session.booked_by_staff.client").map { _1.dig("to", "id") }
  end

  test "client select is always enabled and a private submit with a client books even when rendered as group" do
    sign_in
    client = sub_for(@private, "private", name: "Mona Ali")
    get admin_provider_new_session_path(@private)
    assert_select "select#session_client_id"
    assert_select "select#session_client_id[disabled]", false
    assert_select "select#session_client_id option", text: /Mona Ali/
    assert_includes response.body, "Private only — book for a client (optional)"
    assert_no_match(/press "Update who will be told" to pick a client/, response.body)
    OutboxMessage.delete_all
    post admin_provider_sessions_path(@private), params: add_params(@private, @p_branch, future(4), kind: "private", capacity: "10", client_id: client.id)
    assert_redirected_to admin_provider_session_path(@private, @private.session_slots.order(:created_at).last.id)
    assert_equal "Session added and booked for Mona Ali.", flash[:notice]
    assert_equal 1, @private.session_slots.order(:created_at).last.booked_count
  end

  test "group with a client gives the clear message, private with a blank client stays open" do
    sign_in
    client = sub_for(@private, "private")
    assert_no_difference -> { SessionSlot.count } do
      post admin_provider_sessions_path(@private), params: add_params(@private, @p_branch, future(4), client_id: client.id)
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Only a private session can be booked for a client."
    post admin_provider_sessions_path(@private), params: add_params(@private, @p_branch, future(4), kind: "private", capacity: "")
    assert_equal 0, @private.session_slots.order(:created_at).last.booked_count
  end

  test "too soon and too far show the exact messages" do
    sign_in
    post admin_provider_sessions_path(@academy), params: add_params(@academy, @a_branch, Time.current, start: "00:00", end: "01:00")
    assert_response :unprocessable_entity
    assert_includes response.body, "A session must start at least 1 hour from now."
    post admin_provider_sessions_path(@academy), params: add_params(@academy, @a_branch, future(40))
    assert_response :unprocessable_entity
    assert_includes response.body, "You can add sessions up to 30 days ahead."
  end

  test "coach busy re-renders with the clash message" do
    sign_in
    day = future(4)
    make_slot(@academy, @a_branch, day.in_time_zone(ZONE).change(hour: 18).utc, coach: @sara)
    assert_no_difference -> { @academy.session_slots.count } do
      post admin_provider_sessions_path(@academy), params: add_params(@academy, @a_branch, day, coach_id: @sara.id)
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Sara is busy then"
    assert_includes response.body, "Couldn't add the session"
  end

  test "invalid input re-renders with a message and keeps the form" do
    sign_in
    post admin_provider_sessions_path(@academy), params: add_params(@academy, @a_branch, future(4), end: "17:00", capacity: "7")
    assert_response :unprocessable_entity
    assert_includes response.body, "Check the date, times and places"
    assert_includes response.body, 'value="7"'
  end

  test "deactivated provider cannot add" do
    sign_in
    @academy.update!(status: "deactivated")
    get admin_provider_new_session_path(@academy)
    assert_redirected_to admin_provider_sessions_path(@academy)
    assert_no_difference -> { SessionSlot.count } do
      post admin_provider_sessions_path(@academy), params: add_params(@academy, @a_branch, future(4))
    end
    assert_redirected_to admin_provider_sessions_path(@academy)
    assert_equal "This provider is deactivated: sessions can only be cancelled.", flash[:alert]
  end

  test "new shows the preview count and recomputes for the chosen type" do
    sign_in
    sub_for(@academy, "group")
    sub_for(@academy, "private")
    get admin_provider_new_session_path(@academy)
    assert_response :success
    assert_select ".preview-total", text: /1 client/
    get admin_provider_new_session_path(@academy), params: { session: { kind: "private", audience: "women" } }
    assert_select ".preview-total", text: /0 clients/
  end

  test "new lists private clients and hides the coach picker for private coaches" do
    sign_in
    sub_for(@private, "private", name: "Mona Ali")
    get admin_provider_new_session_path(@private), params: { session: { kind: "private" } }
    assert_includes response.body, "Mona Ali"
    assert_select "select[name='session[coach_id]']", false
    get admin_provider_new_session_path(@academy)
    assert_select "select[name='session[coach_id]']"
  end

  test "add session requires login and the index links to it" do
    get admin_provider_new_session_path(@private)
    assert_redirected_to admin_login_path
    sign_in
    get admin_provider_sessions_path(@private)
    assert_select "a[href=?]", admin_provider_new_session_path(@private), text: /Add session/
  end

  test "admin cannot add a session for a coach not assigned to the branch" do
    sign_in
    other = Branch.create!(provider: @academy, name: "Other", status: "active")
    lone = ProviderApp::AcademyCoaches.add!(@academy, name: "Lina", phone: "+201011113333", sports: %w[yoga], branch_ids: [ @a_branch.id ], details: { gender: "female" }).tap { _1.update!(approval_status: "approved") }
    assert_no_difference -> { SessionSlot.count } do
      post admin_provider_sessions_path(@academy), params: add_params(@academy, other, future(4), coach_id: lone.id)
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "That coach is not assigned to this branch."
  end

  test "a session can be added at a hidden branch, with a warning before and after" do
    maadi = @private.branches.create!(name: "Maadi", status: "hidden", governorate: "cairo", area: "maadi")
    sign_in
    get admin_provider_new_session_path(@private)
    assert_select "#hidden_branch_note[hidden]"
    assert_select "option[value='#{maadi.id}'][data-hidden]", text: "Maadi (hidden)"

    form = { branch_id: maadi.id, kind: "group", date: future(3).in_time_zone(ZONE).strftime("%Y-%m-%d"), start: "18:00", end: "19:00", capacity: "8", audience: "mixed" }
    get admin_provider_new_session_path(@private), params: { session: form }
    assert_select "#hidden_branch_note:not([hidden])"
    assert_select ".preview-total", text: /0 clients/

    assert_difference -> { SessionSlot.where(branch_id: maadi.id).count }, 1 do
      post admin_provider_sessions_path(@private), params: { session: form }
    end
    assert_equal "Session added. The branch Maadi is hidden: clients can't see this session until you open the branch, so nobody was told.", flash[:notice]
  end

  test "suspended and pending providers cannot add sessions and the button is hidden" do
    sign_in
    %w[suspended pending_review].each do |status|
      @academy.update!(status: status)
      get admin_provider_sessions_path(@academy)
      assert_select "a[href=?]", admin_provider_new_session_path(@academy), false
      get admin_provider_new_session_path(@academy)
      assert_redirected_to admin_provider_sessions_path(@academy)
      assert_match(/can't add sessions/, flash[:alert])
      assert_no_difference -> { SessionSlot.count } do
        post admin_provider_sessions_path(@academy), params: add_params(@academy, @a_branch, future(4))
      end
      assert_redirected_to admin_provider_sessions_path(@academy)
    end
  end

  test "admin cannot add an owner session (no coach picked) at a branch the owner is not assigned to" do
    sign_in
    other = Branch.create!(provider: @academy, name: "Other", status: "active")
    @owner.coach_branches.where(branch_id: other.id).delete_all
    assert_no_difference -> { SessionSlot.count } do
      post admin_provider_sessions_path(@academy), params: add_params(@academy, other, future(4), coach_id: "")
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "That coach is not assigned to this branch."
  end

  test "an added session with nobody in it is on the list and can be changed from its own page" do
    sign_in
    added = make_slot(@academy, @a_branch, future(3), coach: @sara)
    weekly = AvailabilityRule.create!(sport_id: sport_id("yoga"), provider: @academy, branch_id: @a_branch.id, coach_id: @sara.id, kind: "group", weekday: 1, start_time: "07:00",
                                      end_time: "08:00", capacity: 5, audience: "mixed", published: true).tap { ProviderApp::SlotGenerator.materialize_rule(_1) }
    removed = make_slot(@academy, @a_branch, future(4), coach: @sara, status: "cancelled")
    past = make_slot(@academy, @a_branch, 2.days.ago, coach: @sara)

    get admin_provider_sessions_path(@academy)
    assert_select "a[href='#{admin_provider_session_path(@academy, added.id)}']"
    [ removed, past, weekly.session_slots.first ].each { |s| assert_select "a[href='#{admin_provider_session_path(@academy, s.id)}']", 0 }
    get admin_provider_sessions_path(@academy, range: "recent")
    assert_select "a[href='#{admin_provider_session_path(@academy, past.id)}']", 0

    get admin_provider_session_path(@academy, added.id)
    [ admin_provider_session_time_path(@academy, added.id), admin_provider_session_coach_path(@academy, added.id),
      admin_provider_session_cancel_path(@academy, added.id) ].each { |path| assert_select "a[href='#{path}'] svg" }
    get admin_provider_session_path(@academy, past.id)
    assert_select "a[href='#{admin_provider_session_cancel_path(@academy, past.id)}']", 0

    # The coach app's list keeps to sessions with clients.
    get "/provider/sessions", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.tap { _1.update!(status: "active") }.id)}" }
    assert_not_includes response.parsed_body["data"]["sessions"].map { _1["slotId"] }, added.id
  end

  # A4 Task 8: a session with no coach yet; CoachNa picks a coach or adds one from the session's page.
  test "a session with no coach: the coach page says so and adds a new coach who gets the session" do
    slot = make_slot(@academy, @a_branch, future(3), kind: "group", capacity: 6); book(slot)
    sign_in
    get admin_provider_session_coach_path(@academy, slot.id)
    assert_response :success
    assert_includes response.body, "No coach yet"
    assert_includes response.body, admin_provider_session_new_coach_path(@academy, slot.id)

    post admin_provider_session_new_coach_path(@academy, slot.id), params: { new_coach: { name: "Mona", gender: "female", phone: "01011113333", country: "EG" } }
    assert_redirected_to admin_provider_sessions_path(@academy)
    mona = @academy.gym_users.find_by!(name: "Mona")
    assert_equal "Mona was added, invited and put on this session. 1 client notified.", flash[:notice]
    assert_equal [ mona.id, true ], [ slot.reload.coach_id, slot.coach_changed_by_admin ]
    assert_equal [ sport_id("yoga") ], mona.sport_ids

    other = make_slot(@academy, @a_branch, future(4), kind: "group", capacity: 6); book(other)
    post admin_provider_session_new_coach_path(@academy, other.id), params: { new_coach: { name: "Mona 2", gender: "female", phone: "01011112222", country: "EG" } }
    assert_response :unprocessable_entity
    assert_includes response.body, "This phone already belongs to Sara."
    post admin_provider_session_new_coach_path(@academy, other.id), params: { new_coach: { name: "Nada", phone: "01011114444", country: "EG" } }
    assert_response :unprocessable_entity
    assert_includes response.body, "Fill in the name, choose a gender and give a valid phone number."
    assert_nil other.reload.coach_id
  end
end
