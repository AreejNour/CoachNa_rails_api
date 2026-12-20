require "test_helper"
require "support/weekly_times_races"

# The coach's own save, and others at the same moment.
class ProviderApp::WeeklyTimesRacesTest < ActiveSupport::TestCase
  include WeeklyTimesRaces

  DAYS = [ 0, 2, 4 ].freeze

  def week_at(hour, days = DAYS) = ask_week(days.to_h { [ _1, [ format("%02d:00", hour), format("%02d:00", hour + 3) ] ] })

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
