require "test_helper"
require "support/session_list"

class ProviderApp::SessionListContextTest < ActiveSupport::TestCase
  include SessionListData

  setup do
    freeze_time
    make_academy
  end

  test "two trips for one session and for a hundred, one when there is nothing" do
    assert_equal 1, trips { assert_empty load_list.sessions }.size
    book(session)
    assert_equal 2, trips { load_list }.size
    99.times { |i| book(session(at: (i + 2).hours.from_now, coach: [ @sara, @omar, nil ][i % 3])) }
    assert_equal 2, trips { assert_equal 100, load_list.sessions.size }.size
  end

  test "sessions somebody is in, or whose booking was cancelled by someone" do
    booked, left, staffed = Array.new(3) { session(at: (_1 + 1).days.from_now) }
    book(booked)
    leave(book(left))
    leave(book(staffed), by: "staff")
    session # nobody
    book(session, status: "pending_payment")
    book(session, status: "cancelled") # a seat held and never paid for
    assert_equal [ booked.id, left.id, staffed.id ], listed
  end

  test "added: one-off open sessions ahead that nobody is in" do
    rule = AvailabilityRule.create!(provider: @academy, branch: @branch, kind: "group", weekday: 1, start_time: "10:00", end_time: "11:00", capacity: 5, published: true, audience: "mixed")
    one_off = session
    session(at: 1.hour.ago)
    session(status: "cancelled")
    session(rule: rule)
    session(closed_at: Time.current)
    closed_with_someone = session(at: 2.days.from_now, closed_at: Time.current, booked_count: 1)
    assert_empty listed
    assert_equal [ one_off.id, closed_with_someone.id ], listed(added: true)
  end

  test "from the first moment to the last, which a range with its end left out doesn't have" do
    first, last = 2.days.from_now, 5.days.from_now
    ids = [ first - 1.second, first, last - 1.second, last, last + 1.second ].map { |at| session(at: at).tap { book(_1) }.id }
    assert_equal ids[1..3], listed(window: first..last)
    assert_equal ids[1..2], listed(window: first...last)
  end

  test "by start, then by id" do
    ids = Array.new(5) { session(at: 2.days.from_now).tap { |s| book(s) }.id }.sort
    sooner = session.tap { book(_1) }
    assert_equal [ sooner.id, *ids ], listed
  end

  test "the owner is the same coach as no coach at all; anyone else is only themself" do
    none, owner, sara = [ nil, @owner, @sara ].each_with_index.map { |coach, i| session(coach: coach, at: (i + 1).days.from_now).tap { |s| book(s) }.id }
    assert_equal [ none, owner, sara ], listed
    assert_equal [ none, owner ], listed(coach_id: @owner.id)
    assert_equal [ sara ], listed(coach_id: @sara.id)
    assert_empty listed(coach_id: @omar.id)
    assert_empty listed(coach_id: SecureRandom.uuid)
    assert_empty listed(coach_id: "abc"), "not an id: nobody's sessions, not everybody's"
    assert_equal [ sara ], listed(own_coach_id: @sara.id)
  end

  test "never another provider's sessions" do
    other = Provider.create!(name: "Other", kind: "trainer", status: "approved")
    theirs = session(provider: other, branch: Branch.create!(provider: other, name: "B", status: "active"))
    book(theirs)
    assert_empty listed
    assert_equal [ theirs.id ], listed(provider: other)
  end

  test "everything a session needs is loaded, and as the models read it" do
    rule = AvailabilityRule.create!(provider: @academy, branch: @branch, kind: "group", weekday: 1, start_time: "10:00", end_time: "11:00", capacity: 5, member_seats: 3, published: true, audience: "mixed")
    slot = session(coach: @sara, rule: rule, sport: "swimming", reschedule_note: "x", rescheduled_from: 1.day.ago)
    parent = book(slot)
    child = ClientChild.create!(client: parent.client, first_name: "Youssef", date_of_birth: "2018-01-01", gender: "male", allergies: [ "peanuts" ])
    parent.update!(child: child, left_session: { "returned" => true })
    read = load_list.sessions.sole
    assert_no_trips do
      booking = read.bookings.sole
      assert_equal [ "Main", "Sara", 3 ], [ read.branch.name, read.coach.name, read.rule.member_seats ]
      assert_equal [ "Nour Ali", "Youssef", [ "peanuts" ], nil, [] ],
                   [ booking.client.full_name, booking.child.first_name, booking.child.allergies, booking.switched_to, booking.replacement_requests.to_a ]
    end
    assert_equal SessionSlot.find(slot.id).attributes.slice(*read.attributes.keys), read.attributes
    assert_equal Booking.find(parent.id).attributes.slice(*read.bookings.sole.attributes.keys), read.bookings.sole.attributes
  end

  test "the latest replacement request, and where a client who switched is now" do
    slot = session(coach: @sara)
    gone = leave(book(slot))
    ask_new_time(gone, created_at: 1.hour.ago, status: "accepted")
    ask_new_time(gone, created_at: 2.hours.ago, status: "declined")
    now_at = session(coach: @omar, branch: @zayed, at: 70.days.from_now)
    book(now_at, switched_from: gone.id)
    booking = load_list.sessions.sole.bookings.sole
    assert_no_trips do
      assert_equal [ "accepted" ], booking.replacement_requests.map(&:status)
      assert_equal [ now_at.id, "Zayed", "Omar" ], [ booking.switched_to.slot.id, booking.switched_to.slot.branch.name, booking.switched_to.slot.coach.name ]
    end
  end

  test "no full scan of sessions or bookings when others have many" do
    other = Provider.create!(name: "Busy", kind: "trainer", status: "approved")
    place = Branch.create!(provider: other, name: "B", status: "active")
    client = Client.create!(phone: "+201088800001", password_hash: "x", full_name: "C")
    ActiveRecord::Base.lease_connection.execute(<<~SQL)
      INSERT INTO session_slots (id, provider_id, branch_id, kind, starts_at, ends_at, capacity, booked_count, status, created_at, updated_at)
        SELECT gen_random_uuid(), '#{other.id}', '#{place.id}', 'private', now() + n * interval '1 minute', now() + n * interval '1 minute' + interval '1 hour', 1, 1, 'open', now(), now()
        FROM generate_series(1, 50000) n;
      INSERT INTO bookings (client_id, slot_id, subscription_id, provider_id) SELECT '#{client.id}', id, gen_random_uuid(), provider_id FROM session_slots;
      ANALYZE session_slots; ANALYZE bookings;
    SQL
    book(session)
    trips { load_list }.each do |sql|
      plan = ActiveRecord::Base.lease_connection.select_values("EXPLAIN #{sql}").join("\n")
      assert_no_match(/Seq Scan on (session_slots|bookings)/, plan)
    end
  end
end
