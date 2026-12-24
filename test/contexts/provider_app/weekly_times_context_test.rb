require "test_helper"
require "support/weekly_times"
require "support/crowd"

# The context against the separate reads it replaces: the same rows, every field, in one trip.
class ProviderApp::WeeklyTimesContextTest < ActiveSupport::TestCase
  include WeeklyTimes

  setup do
    freeze_time
    make_place
  end

  test "everything comes in one trip" do
    session(time)
    assert_equal 1, trips { load_context }.size
  end

  test "weekly times and sessions come back as the model reads them, field by field" do
    rule = weekly(sport_id: sport_id("swimming"), note: "Bring a towel", member_seats: 2)
    slot = session(rule, sport_id: sport_id("swimming"), rescheduled_at: 1.hour.ago, rule_starts_at: 2.days.from_now, reschedule_note: "x", cancelled_by_admin: true)
    loaded = load_context
    assert_equal AvailabilityRule.find(rule.id).attributes, loaded.times.sole.attributes
    assert_equal SessionSlot.find(slot.id).attributes, loaded.sessions.sole.attributes
    assert loaded.sessions.sole.persisted?
    assert_not loaded.sessions.sole.changed?
    assert_equal Branch.find(@main.id).attributes, loaded.branches.sole.attributes
  end

  test "people come without their password" do
    people = load_context.members.index_by(&:id)
    assert_equal [ @owner.id, @sara.id ].sort, people.keys.sort
    assert_equal @sara.reload.attributes.except("password_hash"), people[@sara.id].attributes
  end

  # A4: at an academy no coach is nobody's (the academy chooses); the owner's own carry the owner's id.
  test "at an academy the owner is their own id, and no coach is nobody's" do
    named, unnamed = weekly(coach: @owner), weekly(coach: nil, weekday: 1)
    own, nobodys = session(coach: @owner), session(coach: nil, at: 4.days.from_now)
    weekly(coach: @sara, weekday: 2)
    [ @owner, nil ].each do |coach|
      loaded = load_context(coach: coach)
      assert_equal [ named.id ], loaded.times.map(&:id)
      assert_equal [ own.id ], loaded.sessions.map(&:id)
    end
    assert_empty load_context(coach: @omar).times
    assert_not_includes load_context(coach: nil).sessions.map(&:id), nobodys.id
  end

  test "at a private coach the owner is the same coach as no coach at all" do
    @provider.update_columns(kind: "trainer")
    named, unnamed = weekly(coach: @owner), weekly(coach: nil, weekday: 1)
    one_off = session(coach: nil)
    [ @owner, nil ].each do |coach|
      loaded = load_context(coach: coach)
      assert_equal [ named.id, unnamed.id ].sort, loaded.times.map(&:id).sort
      assert_equal [ one_off.id ], loaded.sessions.map(&:id)
    end
  end

  test "per branch: the times with no coach at the branch, and only their sessions" do
    @provider.update_columns(schedule_by: "branch")
    here, there = weekly(coach: nil), weekly(coach: nil, branch: @zayed)
    weekly(coach: @owner, weekday: 1)
    mine, single = session(here), session(coach: nil, at: 5.days.from_now)
    loaded = load_context(coach: nil)
    assert_equal [ here.id ], loaded.times.map(&:id)
    assert_equal [ mine.id ], loaded.sessions.map(&:id)
    assert_not_includes loaded.times.map(&:id), there.id
    assert_not_includes loaded.sessions.map(&:id), single.id
  end

  test "a coach's times at every branch, and the branches they are at" do
    here, there = weekly, weekly(branch: @zayed, weekday: 1)
    loaded = load_context
    assert_equal [ here.id, there.id ].sort, loaded.times.map(&:id).sort
    assert_equal [ @main.id, @zayed.id ].sort, loaded.branches.map(&:id).sort
  end

  test "the groups being edited come whoever's they are, but never another provider's" do
    mine = weekly(coach: @omar)
    other = Provider.create!(name: "Other", kind: "trainer", status: "approved")
    theirs = AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: other, branch: Branch.create!(provider: other, name: "B", status: "active"), kind: "group", weekday: 1, start_time: "10:00", end_time: "11:00",
                                      capacity: 5, published: true, audience: "mixed")
    slot = session(mine)
    loaded = load_context(times: [ mine, theirs ])
    assert_equal [ mine.id ], loaded.times.map(&:id)
    assert_equal [ slot.id ], loaded.sessions.map(&:id)
  end

  test "coming sessions in any status, and those moved away from a coming date" do
    rule = weekly
    kept = [ session(rule), session(rule, at: 4.days.from_now, status: "cancelled"), session(rule, at: 5.days.from_now, closed_at: Time.current),
             session(rule, at: 2.hours.ago, rule_starts_at: 6.days.from_now, rescheduled_at: Time.current), session(rule, at: 7.days.from_now, coach: @omar),
             session(at: 8.days.from_now) ]
    session(rule, at: 1.day.ago)
    session(nil, at: 9.days.from_now, coach: @omar)
    assert_equal kept.map(&:id).sort, load_context.sessions.map(&:id).sort
  end

  test "the weekly time of a session handed to this coach comes too" do
    rule = weekly(coach: @omar)
    session(rule, coach: @sara, coach_changed_at: Time.current)
    assert_equal [ rule.id ], load_context.times.map(&:id)
  end

  test "what each session's bookings say" do
    slots = { none: [], booked: %w[booked], paying: %w[pending_payment], left: %w[cancelled], both: %w[cancelled booked] }.each_with_index.to_h do |(name, statuses), i|
      slot = session(at: (i + 2).days.from_now)
      statuses.each { book(slot, _1) }
      [ name, slot.id ]
    end
    bookings = load_context.bookings
    said = slots.transform_values { |id| bookings.fetch(id).then { [ _1.any, _1.booked, _1.held ] } }
    assert_equal({ none: [ false, false, false ], booked: [ true, true, true ], paying: [ true, false, true ], left: [ true, false, false ], both: [ true, true, true ] }, said)
  end

  test "whether the coach is at the branch, and what the user's roles allow where" do
    role = Role.create!(provider: @provider, name: "Desk", permissions: %w[schedule.manage])
    UserBranchRole.create!(gym_user: @omar, role: role, branch: @zayed)
    assert_equal [ @owner.id, @sara.id ].sort, load_context.assigned_ids.sort
    assert_empty load_context(branch: @zayed).assigned_ids
    assert_equal [ { "branch_id" => @zayed.id, "permissions" => %w[schedule.manage] } ], load_context(user: @omar).roles
    assert_empty load_context(user: nil).roles
  end

  test "a row's version changes when the row does, and only then" do
    rule = weekly
    slot = session(rule)
    before = load_context.versions
    assert_equal [ rule.id, slot.id ].sort, before.keys.sort
    assert_equal before, load_context.versions
    slot.update!(booked_count: 1)
    # One transaction writes a row once for other readers: the test's own savepoint gives the new version.
    assert_not_equal before[slot.id], load_context.versions[slot.id]
    assert_equal before[rule.id], load_context.versions[rule.id]
  end

  test "an id that is no id finds nothing, instead of an error" do
    loaded = load_context(coach: "abc", branch: "'; drop", times: [ "nope", nil, 5 ])
    assert_empty loaded.branches
    assert_empty loaded.times
  end

  test "no weekly times and no sessions: empty lists" do
    loaded = load_context(coach: @omar)
    assert_equal [ [], [], {}, {} ], [ loaded.times, loaded.sessions, loaded.bookings, loaded.versions ]
  end

  test "with many sessions in the tables, no table of sessions or bookings is read in full" do
    rule = weekly
    ActiveRecord::Base.lease_connection.execute(<<~SQL)
      INSERT INTO session_slots (id, provider_id, branch_id, kind, starts_at, ends_at, capacity, sport_id, created_at, updated_at)
        SELECT gen_random_uuid(), p.id, p.branch, 'group', now() + n * interval '1 minute', now() + n * interval '1 minute' + interval '1 hour', 8, md5('coachna-sport:swimming')::uuid, now(), now()
        FROM generate_series(1, 50000) n CROSS JOIN (SELECT '#{other_place.id}'::uuid AS id, '#{@other_branch.id}'::uuid AS branch) p;
      INSERT INTO bookings (client_id, slot_id, subscription_id, provider_id) SELECT '#{@client.id}', id, '#{@sub.id}', provider_id FROM session_slots;
      ANALYZE session_slots; ANALYZE bookings;
    SQL
    book(session(rule))
    sql = trips { load_context }.sole
    plan = ActiveRecord::Base.lease_connection.select_values("EXPLAIN #{sql}").join("\n")
    assert_no_match(/Seq Scan on (session_slots|bookings)/, plan)
  end

  def other_place
    @other ||= Provider.create!(name: "Busy", kind: "trainer", status: "approved").tap { @other_branch = Branch.create!(provider: _1, name: "B", status: "active") }
  end

  test "with many weekly times in the tables, none is read in full" do
    rule = weekly(coach: @omar)
    400.times { |n| session(rule, at: (n + 1).hours.from_now, coach: @sara, coach_changed_at: Time.current) }
    Crowd.add(@client, @sub)
    scans = full_scans { assert_equal [ rule.id ], load_context.times.map(&:id) }
    assert_empty scans - %w[roles user_branch_roles sports] # Crowd adds nothing to the first two; `sports` (11 rows) is read whole on purpose
  end
end
