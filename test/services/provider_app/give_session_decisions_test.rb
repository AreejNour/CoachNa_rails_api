require "test_helper"
require "support/give_session"

# SessionService.give, SessionNoticeService and SessionChangeMapper: what is decided, without the database.
class ProviderApp::GiveSessionDecisionsTest < ActiveSupport::TestCase
  include GiveSession

  setup do
    freeze_time
    make_given
    @admin = AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
  end

  def decide(by: @owner, note: nil, **)
    loaded = change(**)
    assert_no_trips do
      given = ProviderApp::SessionService.give(loaded, by: by, note: note)
      notices = ProviderApp::SessionNoticeService.new(loaded, by: by).given(note: note)
      [ given, notices, ProviderApp::SessionChangeMapper.call(loaded, given, notices) ]
    end
  end

  def told(**) = decide(**)[1].map { [ _1.type, _1.to[:id] ] }

  test "its new values" do
    values = decide(note: "ill").first.values
    assert_equal({ coach_id: @omar.id, coach_changed_at: Time.current, coach_changed_from_name: "Sara", coach_change_note: "ill", coach_changed_by: @owner.id,
                   coach_changed_by_admin: false, closed_at: nil }, values)
    assert_nil decide(to: @owner).first.values[:coach_id]
    assert_equal [ @admin.id, true ], decide(by: @admin).first.values.values_at(:coach_changed_by, :coach_changed_by_admin)
  end

  test "a closed session goes back on sale, unless the place no longer offers its type" do
    @slot.update!(closed_at: 1.hour.ago)
    assert_nil decide.first.values[:closed_at]
    @academy.update!(audiences: %w[women])
    assert_equal @slot.closed_at, decide.first.values[:closed_at]
  end

  test "only the empty private times under its hour go" do
    empty = session(coach: @omar, at: @slot.starts_at + 30.minutes)
    session(coach: @omar, at: @slot.ends_at)
    assert_equal [ empty.id ], decide.first.cancelled.map(&:id)
    assert_equal [ empty.id ], decide.last.cancel.pluck(:id)
  end

  test "who hears: both coaches, never the one who did it; the owner when CoachNa did" do
    assert_equal [ [ "session_assigned", @omar.id ], [ "session_unassigned", @sara.id ] ], told
    assert_equal [ [ "session_unassigned", @sara.id ] ], told(to: @owner)
    assert_equal [ [ "session_assigned", @omar.id ], [ "session_unassigned", @sara.id ], [ "session_coach_changed_by_admin", @owner.id ] ], told(by: @admin)
    assert_equal [ [ "session_assigned", @owner.id ], [ "session_unassigned", @sara.id ] ], told(by: @admin, to: @owner)
    @sara.update!(status: "removed")
    assert_equal [ [ "session_assigned", @omar.id ] ], told
  end

  test "a client with two places is told once, about their first booked one" do
    first = seat(created_at: 3.hours.ago, status: "pending_payment")
    kid = ClientChild.create!(client_id: first.client_id, first_name: "Ali", date_of_birth: "2017-01-01", gender: "male")
    first.update!(child: kid)
    booked = Booking.create!(client: first.client, slot: @slot, provider: @academy, subscription_id: SecureRandom.uuid, status: "booked", created_at: 1.hour.ago)
    notices = decide[1].select { _1.to[:type] == "client" }
    assert_equal [ booked.id ], notices.map { _1.data[:bookingId] }
  end

  test "each message has its rows: the push knows its notification, and they keep their order" do
    client = seat.client
    client.update!(email: "nour@example.com")
    rows = decide(note: "ill").last
    assert_equal %w[push whatsapp email push push], rows.messages.pluck(:kind)
    assert_equal rows.notifications.pluck(:id), rows.messages.select { _1[:kind] == "push" }.map { _1[:payload][:notificationId] }
    assert_equal rows.messages.pluck(:created_at), rows.messages.pluck(:created_at).uniq.sort
    assert_equal [ "nour@example.com", "Nour" ], rows.messages[2][:payload].values_at(:to, :firstName)
    client.update!(email: "")
    assert_equal %w[push whatsapp push push], decide.last.messages.pluck(:kind)
  end
end
