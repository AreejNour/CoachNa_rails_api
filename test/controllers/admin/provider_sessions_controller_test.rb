require "test_helper"

class Admin::ProviderSessionsControllerTest < ActionDispatch::IntegrationTest
  ZONE = ProviderApp::ScheduleTime::ZONE

  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    @private = create_provider("Hana Coach")
    @p_branch = @private.branches.sole
    @academy = create_provider("Stars Academy", kind: "academy", sports: [])
    @a_branch = @academy.branches.sole
    @owner = @academy.gym_users.owner.sole
    @sara = ProviderApp::AcademyCoaches.add!(@academy, name: "Sara", phone: "+201011112222", sports: %w[yoga], branch_ids: nil)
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
    SessionSlot.create!({ provider: provider, branch: branch, coach_id: coach&.id, kind: "private", capacity: 1,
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
    get admin_provider_sessions_path(@private, range: "recent")
    assert_includes response.body, "Omar"
    assert_not_includes response.body, "Mona"
    assert_not_includes response.body, admin_provider_session_cancel_path(@private, old.id)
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

  test "cancel succeeds, notifies clients and records the admin" do
    slot = make_slot(@private, @p_branch, future(3)); book(slot); book(slot, "Dina Fawzy")
    sign_in
    assert_difference -> { client_pushes.size }, 2 do
      post admin_provider_session_cancel_path(@private, slot.id), params: { session: { reason: "Coach unwell" } }
    end
    assert_redirected_to admin_provider_sessions_path(@private)
    assert_equal "Session cancelled. 2 clients notified.", flash[:notice]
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
    assert_equal 1, client_pushes.size
  end

  test "change time errors re-render with a message" do
    slot = make_slot(@private, @p_branch, future(3))
    other = make_slot(@private, @p_branch, future(5, 17))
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
    make_slot(@private, @p_branch, future(6, 14))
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
    assert_nil slot.coach_id
    assert_equal "Sara", slot.coach_changed_from_name
  end

  test "change coach errors re-render" do
    slot = make_slot(@academy, @a_branch, future(3), coach: @sara)
    make_slot(@academy, @a_branch, slot.starts_at, coach: nil)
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
end
