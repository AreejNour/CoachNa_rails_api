require "test_helper"
require "support/give_session"

class ProviderApp::SessionChangeContextTest < ActiveSupport::TestCase
  include GiveSession

  setup { make_given }

  test "three trips for one client and for a hundred, one when there is no such session" do
    seat
    assert_equal 3, trips { context }.size
    99.times { seat }
    assert_equal 3, trips { assert_equal 100, context.bookings.size }.size
    assert_equal 1, trips { assert_nil ProviderApp::SessionChangeContext.load(provider_id: @academy.id, session_id: "x", coach_id: nil).session }.size
    other = Provider.create!(name: "Other", kind: "academy", status: "approved")
    assert_nil ProviderApp::SessionChangeContext.load(provider_id: other.id, session_id: @slot.id, coach_id: @omar.id).session
  end

  test "the session, its coaches and whether the new one takes clients" do
    loaded = context
    assert_equal [ @slot.id, "Main", @sara.id, @owner.id, @omar.id, true ],
                 [ loaded.session.id, loaded.session.branch.name, loaded.coach.id, loaded.owner.id, loaded.new_coach.id, loaded.takes_clients ]
    @omar.update!(approval_status: "waiting")
    assert_equal false, context.takes_clients
    @slot.update!(coach_id: nil)
    assert_equal @owner.id, context.coach.id
    stranger = GymUser.create!(provider: Provider.create!(name: "Other", kind: "academy", status: "approved"), name: "Z", phone: "+201012369999", password_hash: "x", status: "active")
    assert_nil context(to: stranger).new_coach
    assert_nil context(to: nil).new_coach
  end

  test "who is in it, and not who left" do
    booked, paying = seat, seat(status: "pending_payment")
    book(@slot, status: "cancelled")
    assert_equal [ booked.id, paying.id ].sort, context.bookings.map(&:id).sort
  end

  test "what the new coach has at that hour is what CoachCalendar counts" do
    [ [ @omar, -30 ], [ @omar, 30 ], [ @omar, 60 ], [ @omar, -60 ], [ @sara, 0 ], [ @owner, 0 ], [ nil, 15 ] ].each { |coach, minutes| session(coach: coach, at: @slot.starts_at + minutes.minutes) }
    session(coach: @omar, at: @slot.starts_at, status: "cancelled")
    session(coach: @omar, at: @slot.starts_at, closed_at: Time.current)
    session(coach: @omar, at: @slot.starts_at, closed_at: Time.current, booked_count: 1)
    { @omar => 3, @owner => 2 }.each do |coach, count|
      calendar = ProviderApp::CoachCalendar
      want = calendar.overlapping(calendar.slots(@academy, coach.is_owner ? nil : coach.id, except: @slot), @slot.starts_at, @slot.ends_at).order(:starts_at, :id).ids
      assert_equal count, want.size
      assert_equal want, context(to: coach).at_that_hour.map(&:id)
    end
  end

  test "giving a session with a hundred clients reads no table in full" do
    make_others
    100.times { seat }
    session(coach: @omar, at: @slot.starts_at)
    ActiveRecord::Base.lease_connection.execute("ANALYZE")
    assert_empty full_scans { context }
    assert_empty full_scans { ProviderApp::SessionListContext.one(provider_id: @academy.id, session_id: @slot.id) }
    assert_empty full_scans { give }
  end
end
