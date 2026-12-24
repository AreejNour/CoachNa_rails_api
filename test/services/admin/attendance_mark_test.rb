require "test_helper"

class Admin::AttendanceMarkTest < ActiveSupport::TestCase
  setup do
    admin = AdminUser.create!(email: "t@coachna.app", name: "T", password: "Secret123")
    @provider = Admin::ProviderCreation.call(admin: admin, params: {
      kind: "trainer", name: "Hana", owner_name: "Hana", phone: "1000000002", country: "EG", sports: [ "padel" ],
      branches: { "0" => { name: "", governorate: "giza", area: "sheikh_zayed" } }, commission: "15", owner_sports: [ "yoga" ]
    })
    @branch = @provider.branches.sole
    @client = Client.create!(phone: "+201088800001", password_hash: "x", full_name: "Mona Ali")
  end

  def booking_on(starts_at, status: "booked", slot_status: "open")
    slot = SessionSlot.create!(sport_id: sport_id("padel"), provider: @provider, branch: @branch, kind: "private", capacity: 1, starts_at: starts_at,
                               ends_at: starts_at + 1.hour, booked_count: 1, status: slot_status)
    Booking.create!(client: @client, slot: slot, provider: @provider, subscription_id: SecureRandom.uuid, party_size: 1, status: status)
  end

  test "marks a started session, overriding the client's own mark, without any notification" do
    booking = booking_on(2.hours.ago)
    booking.update!(attendance: "attended", attendance_marked_at: 1.hour.ago)
    assert_no_difference "OutboxMessage.count" do
      Admin::AttendanceMark.call(slot: booking.slot, booking: booking, attendance: "missed")
    end
    booking.reload
    assert_equal "missed", booking.attendance
    assert booking.attendance_marked_by_admin
  end

  test "refuses before the start, on a cancelled slot, a non-booked booking, another slot and a bad value" do
    upcoming = booking_on(2.days.from_now)
    assert_raises(ApiError) { Admin::AttendanceMark.call(slot: upcoming.slot, booking: upcoming, attendance: "attended") }
    cancelled = booking_on(2.hours.ago, slot_status: "cancelled")
    assert_raises(ApiError) { Admin::AttendanceMark.call(slot: cancelled.slot, booking: cancelled, attendance: "attended") }
    gone = booking_on(3.hours.ago, status: "cancelled")
    assert_raises(ApiError) { Admin::AttendanceMark.call(slot: gone.slot, booking: gone, attendance: "attended") }
    ok = booking_on(4.hours.ago)
    assert_raises(ApiError) { Admin::AttendanceMark.call(slot: gone.slot, booking: ok, attendance: "attended") }
    assert_raises(ApiError) { Admin::AttendanceMark.call(slot: ok.slot, booking: ok, attendance: "late") }
    assert_nil ok.reload.attendance
  end
end
