require "test_helper"
require "support/weekly_times"

# Several people at the same moment, on real connections: nothing here is rolled back, so it deletes its own rows.
class ProviderApp::WeeklyTimesRacesTest < ActiveSupport::TestCase
  include WeeklyTimes

  self.use_transactional_tests = false
  Writer = ProviderApp::WeeklyTimesWriter
  DAYS = [ 0, 2, 4 ].freeze

  setup { make_place }

  teardown do
    SessionReplacementRequest.where(booking_id: Booking.where(provider_id: @provider.id).select(:id)).delete_all
    [ Booking, SessionSlot, AvailabilityRule ].each { _1.where(provider_id: @provider.id).delete_all }
    SportDocumentFile.where(gym_user_id: GymUser.where(provider_id: @provider.id).select(:id)).delete_all
    CoachBranch.where(branch_id: [ @main.id, @zayed.id ]).delete_all
    [ GymUser, Branch, Subscription ].each { _1.where(provider_id: @provider.id).delete_all }
    Client.where(id: @client.id).delete_all
    Provider.where(id: @provider.id).delete_all
  end

  # ---- The others

  # A connection of its own, as another server's.
  def elsewhere
    db = PG.connect(ActiveRecord::Base.connection_db_config.configuration_hash.then { { host: _1[:host], port: _1[:port], dbname: _1[:database], user: _1[:username], password: _1[:password] }.compact })
    yield db
  ensure
    db&.close
  end

  # A client's purchase (coaches_api seat-hold.ts): the sessions in id order, refused when one isn't on sale, then booked.
  # `connected` is told when it is about to start; `holding` runs while the sessions are locked.
  def buy(ids, connected: nil, &holding)
    elsewhere do |db|
      connected&.push(true)
      db.exec("BEGIN")
      rows = db.exec_params("SELECT status, closed_at FROM session_slots WHERE id = ANY($1::uuid[]) ORDER BY id FOR UPDATE", [ "{#{ids.join(",")}}" ]).to_a
      holding&.call
      unless rows.size == ids.size && rows.all? { _1["status"] == "open" && _1["closed_at"].nil? }
        db.exec("ROLLBACK")
        next :refused
      end
      ids.each { db.exec_params("INSERT INTO bookings (client_id, slot_id, subscription_id, provider_id, status) VALUES ($1, $2, $3, $4, 'booked')", [ @client.id, _1, @sub.id, @provider.id ]) }
      db.exec_params("UPDATE session_slots SET booked_count = booked_count + 1 WHERE id = ANY($1::uuid[])", [ "{#{ids.join(",")}}" ])
      db.exec("COMMIT")
      :booked
    rescue PG::TRDeadlockDetected
      :deadlock
    end
  end

  # The hourly job (coaches_api extend-weekly.ts): it holds the weekly time, unless somebody else does, and adds a session.
  def hourly_job(rule, &holding)
    elsewhere do |db|
      db.exec("BEGIN")
      time = db.exec_params("SELECT start_time, weekday FROM availability_rules WHERE id = $1 FOR SHARE SKIP LOCKED", [ rule.id ]).first
      holding&.call
      if time
        day = (57..63).map { ZONE.today + _1 }.find { _1.wday == time["weekday"].to_i }
        at = ZONE.local(day.year, day.month, day.day, time["start_time"].to_i)
        db.exec_params(<<~SQL, [ @provider.id, @main.id, rule.id, rule.kind, at.utc.iso8601, (at + 1.hour).utc.iso8601, @sara.id ])
          INSERT INTO session_slots (provider_id, branch_id, rule_id, kind, starts_at, ends_at, capacity, created_at, updated_at, coach_id)
          VALUES ($1, $2, $3, $4, $5, $6, 8, now(), now(), $7) ON CONFLICT DO NOTHING
        SQL
      end
      db.exec("COMMIT")
      time ? :added : :skipped
    end
  end

  # ---- Helpers

  def week_at(hour, days = DAYS) = ask_week(days.to_h { [ _1, [ format("%02d:00", hour), format("%02d:00", hour + 3) ] ] })
  def free = SessionSlot.where(provider_id: @provider.id, status: "open", booked_count: 0).order(:starts_at).to_a
  def bookings_without_session = Booking.where(provider_id: @provider.id).where.not(slot_id: SessionSlot.select(:id)).count

  # Open and empty, but not what its weekly time says.
  def wrong_open_sessions
    rules = AvailabilityRule.where(provider_id: @provider.id).index_by(&:id)
    free.reject(&:closed_at).reject { |slot| rules[slot.rule_id]&.then { _1.published && ProviderApp::SlotGenerator.on_time?(_1, slot) } }
  end

  # Runs `meanwhile` between the read and the first write. Returns how many times it wrote.
  def counting_writes(meanwhile = nil)
    real, count = Writer.method(:save!), 0
    swap_method(Writer, :save!, lambda { |rows|
      count += 1
      meanwhile&.call if count == 1
      real.call(rows)
    }) { yield }
    count
  end

  # Starts `other`, waits until it holds its rows, and lets go of them once `block` waits for them.
  def while_held(other)
    held, let_go = Queue.new, Queue.new
    thread = Thread.new { other.call(-> { held << 1; let_go.pop }) }
    held.pop
    waiter = Thread.new { wait_until_somebody_waits; let_go << 1 }
    yield
    [ thread.value, waiter.value ].first
  ensure
    let_go << 1
  end

  def wait_until_somebody_waits
    elsewhere do |db|
      200.times do
        break if db.exec("SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND wait_event_type = 'Lock'").getvalue(0, 0).to_i.positive?

        sleep 0.01
      end
    end
  end

  # ---- What happens

  test "a client books a session we were about to delete, between the read and the write" do
    save(week: week_at(10))
    slot = free.last
    writes = counting_writes(-> { assert_equal :booked, buy([ slot.id ]) }) { save(week: week_at(14)) }
    assert_equal 2, writes
    assert slot.reload.closed_at # kept for its client, on sale no more
    assert_equal 0, bookings_without_session
    assert_empty wrong_open_sessions
  end

  test "a client is in the middle of buying when we write" do
    save(week: week_at(10))
    slot = free.last
    bought = while_held(->(hold) { buy([ slot.id ], &hold) }) { save(week: week_at(14)) }
    assert_equal :booked, bought
    assert slot.reload.closed_at
    assert_equal 0, bookings_without_session
    assert_empty wrong_open_sessions
  end

  test "a client wants a session we are deleting: told it is gone" do
    save(week: week_at(10))
    ids = free.last(4).map(&:id)
    save(week: week_at(14))
    assert_equal :refused, buy(ids)
  end

  test "30 clashes with a client buying 4 of the same sessions: no deadlock, nobody without a session" do
    deadlocks = writes = 0
    real = Writer.method(:save!)
    bought = Array.new(30) do |i|
      [ Booking, SessionSlot, AvailabilityRule ].each { _1.where(provider_id: @provider.id).delete_all }
      save(week: week_at(10))
      ids = free.sample(4).map(&:id)
      client = nil
      clash = lambda do |rows|
        writes += 1
        if client.nil?
          connected = Queue.new
          client = Thread.new { buy(ids, connected: connected) }
          connected.pop
          sleep(i % 10 * 0.001) # the client is a little before us, beside us, or done
        end
        real.call(rows)
      rescue ActiveRecord::Deadlocked
        deadlocks += 1
        raise
      end
      swap_method(Writer, :save!, clash) { save(week: week_at(14)) }
      result = client.value
      assert_equal 0, bookings_without_session
      assert_empty wrong_open_sessions
      result
    end
    assert_empty bought - %i[booked refused]
    assert_equal 0, deadlocks
    assert_operator writes, :>, 30, "no client ever got in between"
    puts "bought #{bought.tally}, writes #{writes}" if ENV["SHOW"]
  end

  test "a client books another session of the coach without waiting for the save" do
    save(week: week_at(10), groups: [ ask_group([ 5 ], at: "20:00", to: "21:00") ])
    other = SessionSlot.find_by!(provider_id: @provider.id, kind: "group")
    waited = nil
    lock = ->(*, payload) do
      next if waited || !payload[:sql].include?("FOR UPDATE")

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_equal :booked, Timeout.timeout(5) { buy([ other.id ]) } # our transaction is open and holds its lock
      waited = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    end
    ActiveSupport::Notifications.subscribed(lock, "sql.active_record") { save(week: week_at(14)) }
    assert waited, "the save never locked"
  end

  test "the hourly job adds a session for a time we are deleting" do
    save(groups: [ ask_group ])
    rule = AvailabilityRule.find_by!(provider_id: @provider.id)
    job = while_held(->(hold) { hourly_job(rule, &hold) }) { save(groups: [ ask_group([], of: [ rule ]) ]) }
    assert_equal :added, job
    assert_empty free
  end

  test "the hourly job adds a session at the hour a time had before us" do
    save(groups: [ ask_group ])
    rule = AvailabilityRule.find_by!(provider_id: @provider.id)
    job = while_held(->(hold) { hourly_job(rule, &hold) }) { save(groups: [ ask_group(of: [ rule ], at: "19:00", to: "20:00") ]) }
    assert_equal :added, job
    assert_empty wrong_open_sessions
  end

  # The small lock covers only sessions the save changes. This one it only looked at. Accepted by the project owner 2026-12-17.
  test "a client books the coach's other session at a new group's hour, between the read and the write: both stay" do
    travel_to(Time.current.change(usec: 0)) do
      date = ZONE.today.then { |today| (8..14).map { today + _1 }.find(&:sunday?) }
      other = session(at: ZONE.local(date.year, date.month, date.day, 17))
      writes = counting_writes(-> { assert_equal :booked, buy([ other.id ]) }) { save(groups: [ ask_group ]) }
      assert_equal 1, writes
      assert_equal 1, free.count { _1.starts_at == other.starts_at }
    end
  end

  # Accepted by the project owner 2026-12-17: no lock on the coach's schedule. Both are saved; the coach sees the time twice.
  test "the same new group saved twice at the same moment is there twice" do
    counting_writes(-> { ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: @provider, user: @owner, input: read_input(groups: [ ask_group ])) }) { save(groups: [ ask_group ]) }
    assert_equal 2, AvailabilityRule.where(provider_id: @provider.id).count
  end
end
