require "test_helper"
require "support/give_session"

class ProviderApp::SessionChangeContextTest < ActiveSupport::TestCase
  include GiveSession

  setup { make_given }

  test "three trips for one client and for a hundred, one when there is no such session" do
    seat
    assert_equal 3, trips { context }.size
    99.times { seat }
    assert_equal 3, trips { assert_equal 100, context.places.size }.size
    assert_equal 1, trips { assert_nil ProviderApp::SessionChangeContext.load(provider_id: @academy.id, session_id: "x", coach_id: nil).session }.size
    other = Provider.create!(name: "Other", kind: "academy", status: "approved")
    assert_nil ProviderApp::SessionChangeContext.load(provider_id: other.id, session_id: @slot.id, coach_id: @omar.id).session
  end

  test "the session, its coaches and whether the new one takes clients" do
    loaded = context
    assert_equal [ @slot.id, "Main", @sara.id, @owner.id, @omar.id, true ],
                 [ loaded.session.id, loaded.session.branch.name, loaded.coach.id, loaded.owner.id, loaded.new_coach.id, loaded.takes_clients ]
    @omar.update!(approval_status: "rejected") # A3: a waiting coach takes clients; a rejected one doesn't
    assert_equal false, context.takes_clients
    @slot.update!(coach_id: nil)
    assert_nil context.coach, "at an academy no coach is nobody yet (A4), not the owner"
    stranger = GymUser.create!(provider: Provider.create!(name: "Other", kind: "academy", status: "approved"), name: "Z", phone: "+201012369999", password_hash: "x", status: "active")
    assert_nil context(to: stranger).new_coach
    assert_nil context(to: nil).new_coach
  end

  test "who is in it, and not who left" do
    booked, paying = seat, seat(status: "pending_payment")
    book(@slot, status: "cancelled")
    assert_equal [ booked.id, paying.id ].sort, context.places.map { _1.booking.id }.sort
  end

  test "what the new coach has at that hour is what CoachCalendar counts" do
    [ [ @omar, -30 ], [ @omar, 30 ], [ @omar, 60 ], [ @omar, -60 ], [ @sara, 0 ], [ @owner, 0 ], [ nil, 15 ] ].each { |coach, minutes| session(coach: coach, at: @slot.starts_at + minutes.minutes) }
    session(coach: @omar, at: @slot.starts_at, status: "cancelled")
    session(coach: @omar, at: @slot.starts_at, closed_at: Time.current)
    session(coach: @omar, at: @slot.starts_at, closed_at: Time.current, booked_count: 1)
    # The session with no coach (at +15) is nobody's at an academy (A4), not the owner's.
    { @omar => 3, @owner => 1 }.each do |coach, count|
      calendar = ProviderApp::CoachCalendar
      want = calendar.overlapping(calendar.slots(@academy, coach.id, except: @slot), @slot.starts_at, @slot.ends_at).order(:starts_at, :id).ids
      assert_equal count, want.size
      assert_equal want, context(to: coach).at_that_hour.map(&:id)
    end
  end

  test "giving a session with a hundred clients reads no table in full" do
    make_others
    make_other_purchases
    100.times { seat }
    session(coach: @omar, at: @slot.starts_at)
    ActiveRecord::Base.lease_connection.execute("ANALYZE")
    assert_empty full_scans { context }
    # `sports` (11 rows) is read whole on purpose for the key the app gets (sports table, D1).
    assert_empty full_scans { ProviderApp::SessionListContext.one(provider_id: @academy.id, session_id: @slot.id) } - %w[sports]
    assert_empty full_scans { give } - %w[sports]
  end

  test "moving: three trips for one client and for a hundred, and no table read in full" do
    places = [ buyer, buyer(single: true) ]
    later = 5.days.from_now
    load = -> { ProviderApp::SessionChangeContext.load(provider_id: @academy.id, session_id: @slot.id, starts_at: later) }
    assert_equal 3, trips { load.call }.size
    make_others
    make_other_purchases
    places += Array.new(98) { |i| buyer(single: i.even?) }
    places.first(40).each { busy_at(_1, later) }
    session(coach: @sara, at: later)
    ActiveRecord::Base.lease_connection.execute("ANALYZE")
    assert_equal 3, trips { assert_equal 100, load.call.places.size }.size
    assert_empty full_scans { load.call }
    assert_empty full_scans { move(at: later) } - %w[sports] # read whole on purpose (D1)
  end

  test "cancelling: two trips for one client and for a hundred, and no table read in full" do
    buyer
    load = -> { ProviderApp::SessionChangeContext.load(provider_id: @academy.id, session_id: @slot.id, cancelling: true) }
    assert_equal 2, trips { load.call }.size
    make_others
    make_other_purchases
    99.times { |i| buyer(single: i.even?) }
    Subscription.where(id: Booking.where(slot_id: @slot.id).limit(40).select(:subscription_id)).update_all(partner_type: "gym", status: "ended")
    ActiveRecord::Base.lease_connection.execute("ANALYZE")
    assert_equal 2, trips { assert_equal 100, load.call.places.size }.size
    assert_empty full_scans { load.call }
    assert_empty full_scans { cancel } - %w[sports] # read whole on purpose (D1)
  end

  test "moving: what each client bought, paid and has at the new hour" do
    later = 5.days.from_now
    package, single = buyer(used: 3), buyer(single: true)
    busy_at(single, later + 30.minutes)
    kid = ClientChild.create!(client_id: package.client_id, first_name: "Ali", date_of_birth: "2017-01-01", gender: "male")
    busy_at(package.tap { _1.child = kid }, later) # the child's session, not the parent's
    places = ProviderApp::SessionChangeContext.load(provider_id: @academy.id, session_id: @slot.id, starts_at: later).places.index_by { _1.booking.id }
    assert_equal [ 3, 8, false, nil ], places[package.id].then { [ _1.subscription.sessions_used, _1.subscription.sessions_total, _1.busy_then, _1.payment ] }
    assert_equal [ nil, true, 25_000, false ], places[single.id].then { [ _1.subscription.provider_package_id, _1.busy_then, _1.payment.amount_piastres, _1.payment.refunded ] }
  end
end
