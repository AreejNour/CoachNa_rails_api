require "test_helper"

class Admin::CoachReassignControllerTest < ActionDispatch::IntegrationTest
  ZONE = ProviderApp::ScheduleTime::ZONE

  setup do
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    @academy = Admin::ProviderCreation.call(admin: @admin, params: {
      kind: "academy", name: "Stars Academy", owner_name: "Owner", phone: "1000000001", country: "EG", sports: %w[yoga],
      branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }, commission: "15", owner_sports: [ "yoga" ]
    })
    @branch = @academy.branches.sole
    @sara = ProviderApp::AcademyCoaches.add!(@academy, name: "Sara", phone: "+201011112222", sports: %w[yoga], branch_ids: nil, details: { gender: "female" }).tap { _1.update!(approval_status: "approved") }
    @lina = ProviderApp::AcademyCoaches.add!(@academy, name: "Lina", phone: "+201011113333", sports: %w[yoga], branch_ids: nil, details: { gender: "female" }).tap { _1.update!(approval_status: "approved") }
    @n = 0
  end

  def sign_in = post("/admin/login", params: { email: "team@coachna.app", password: "Secret123" })

  def future(days, hour = 10) = (Time.current + days.days).in_time_zone(ZONE).change(hour: hour, min: 0).utc

  def booked_slot(coach, starts_at, name = "Mona Ali")
    slot = SessionSlot.create!(provider: @academy, branch: @branch, coach_id: coach&.id, kind: "private", capacity: 1,
                               starts_at: starts_at, ends_at: starts_at + 1.hour, booked_count: 1, sport_id: sport_id("yoga"))
    @n += 1
    client = Client.create!(phone: format("+2010888%05d", @n), password_hash: "x", full_name: name)
    Booking.create!(client: client, slot: slot, provider: @academy, subscription_id: SecureRandom.uuid, party_size: 1, status: "booked")
    slot
  end

  test "requires login" do
    get admin_provider_coach_reassign_path(@academy, @sara.id)
    assert_redirected_to admin_login_path
  end

  test "lists exactly the coach's booked upcoming open sessions" do
    mine = booked_slot(@sara, future(3), "Mona Ali")
    booked_slot(@lina, future(3, 12), "Layla Said")
    booked_slot(@sara, future(-2), "Past Person")
    cancelled = booked_slot(@sara, future(4)); cancelled.update!(status: "cancelled")
    sign_in
    get admin_provider_coach_reassign_path(@academy, @sara.id)
    assert_response :success
    assert_includes response.body, "Reassign Sara's sessions before removing them"
    assert_includes response.body, "0 of 1 done, 1 left"
    assert_includes response.body, "Mona"
    assert_not_includes response.body, "Layla"
    assert_not_includes response.body, "Past Person"
    assert_includes response.body, admin_provider_session_coach_path(@academy, mine.id, return_to: admin_provider_coach_reassign_path(@academy, @sara.id))
    assert_includes response.body, CGI.escapeHTML(admin_provider_session_cancel_path(@academy, mine.id, leaving: @sara.id, return_to: admin_provider_coach_reassign_path(@academy, @sara.id)))
    assert_match(/disabled[^>]*>.*Remove Sara · 1 session left/m, response.body)
  end

  test "pick coach and cancel return to the page and show the done rows" do
    a = booked_slot(@sara, future(3), "Mona Ali")
    b = booked_slot(@sara, future(4), "Omar Hassan")
    back = admin_provider_coach_reassign_path(@academy, @sara.id)
    sign_in
    post admin_provider_session_coach_path(@academy, a.id), params: { return_to: back, session: { coach_id: @lina.id } }
    assert_redirected_to back
    post admin_provider_session_cancel_path(@academy, b.id), params: { return_to: back, leaving: @sara.id, session: { reason: "" } }
    assert_redirected_to back
    assert b.reload.cancelled_coach_leaving
    get back
    assert_includes response.body, "2 of 2 done, 0 left"
    assert_includes response.body, "Now with Lina"
    assert_includes response.body, "Cancelled"
    assert_includes response.body, "clients notified"
    assert_includes response.body, remove_admin_provider_coach_path(@academy, @sara)
  end

  test "a same-named coach's admin-moved session is pending here, not done" do
    other = ProviderApp::AcademyCoaches.add!(@academy, name: "Sara", phone: "+201011114444", sports: %w[yoga], branch_ids: nil, details: { gender: "female" }).tap { _1.update!(approval_status: "approved") }
    slot = booked_slot(@sara, future(3), "Mona Ali")
    slot.update!(coach_changed_by_admin: true, coach_changed_from_name: other.name, coach_changed_at: Time.current)
    sign_in
    get admin_provider_coach_reassign_path(@academy, @sara.id)
    assert_includes response.body, "0 of 1 done, 1 left"
    assert_not_includes response.body, "Now with"
  end

  test "give all moves the free ones and reports the busy one" do
    free = booked_slot(@sara, future(3), "Mona Ali")
    busy = booked_slot(@sara, future(4), "Omar Hassan")
    booked_slot(@lina, busy.starts_at, "Layla Said")
    sign_in
    post admin_provider_coach_reassign_give_all_path(@academy, @sara.id), params: { to_coach_id: @lina.id }
    assert_redirected_to admin_provider_coach_reassign_path(@academy, @sara.id)
    assert_equal @lina.id, free.reload.coach_id
    assert_equal @sara.id, busy.reload.coach_id
    assert_match(/1 moved to Lina; 1 couldn't: .*Lina is busy then/, flash[:alert])
    get admin_provider_coach_reassign_path(@academy, @sara.id)
    assert_includes response.body, "1 of 2 done, 1 left"
  end

  test "give all needs a valid coach" do
    booked_slot(@sara, future(3))
    sign_in
    post admin_provider_coach_reassign_give_all_path(@academy, @sara.id), params: { to_coach_id: @sara.id }
    assert_equal "Choose a coach to give the sessions to.", flash[:alert]
  end

  test "remove works at zero sessions" do
    sign_in
    post remove_admin_provider_coach_path(@academy, @sara)
    assert_redirected_to admin_provider_tab_path(@academy, "coaches")
    assert_equal "removed", @sara.reload.status
  end

  test "removal with booked sessions redirects here and the owner has no page" do
    booked_slot(@sara, future(3))
    sign_in
    post remove_admin_provider_coach_path(@academy, @sara)
    assert_redirected_to admin_provider_coach_reassign_path(@academy, @sara.id)
    get admin_provider_coach_reassign_path(@academy, @academy.gym_users.owner.sole.id)
    assert_redirected_to admin_provider_path(@academy)
  end

  test "deactivated academy is blocked" do
    booked_slot(@sara, future(3))
    @academy.update!(status: "deactivated")
    sign_in
    get admin_provider_coach_reassign_path(@academy, @sara.id)
    assert_redirected_to admin_provider_path(@academy)
    post admin_provider_coach_reassign_give_all_path(@academy, @sara.id), params: { to_coach_id: @lina.id }
    assert_redirected_to admin_provider_path(@academy)
  end
end
