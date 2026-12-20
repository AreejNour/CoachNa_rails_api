require "test_helper"
require "support/weekly_times_races"
require "support/admin_weekly_times"

# An admin changes one weekly time, and others at the same moment.
class Admin::WeeklyTimeRacesTest < ActiveSupport::TestCase
  include WeeklyTimesRaces
  include AdminWeeklyTimes

  setup { @rule = weekly_with_sessions }

  # Its open, empty sessions are exactly what the weekly time says now.
  def assert_in_step
    assert_equal 0, bookings_without_session
    assert_empty wrong_open_sessions
    rule = AvailabilityRule.find_by(id: @rule.id) or return
    open = free.select { _1.rule_id == rule.id && _1.closed_at.nil? }
    assert_empty open.reject { _1.capacity == rule.capacity && _1.kind == rule.kind }
  end

  test "30 times two admins edit one slot at the same moment: both are told it is saved, and one of the two is" do
    again = 0
    real = Writer.method(:save!)
    count = lambda do |rows|
      real.call(rows)
    rescue Writer::Changed, ActiveRecord::Deadlocked
      again += 1
      raise
    end
    swap_method(Writer, :save!, count) do
      30.times do |i|
        hours = [ 10 + (i % 5), 16 + (i % 5) ]
        go = Queue.new
        threads = hours.each_with_index.map do |hour, n|
          Thread.new do
            ActiveRecord::Base.connection_pool.with_connection do
              go.pop
              change(:update, @rule, start_time: "#{hour}:00", end_time: "#{hour + 1}:00", capacity: (n + 3).to_s) && :saved
            end
          end
        end
        2.times { go << true }
        assert_equal %i[saved saved], threads.map { |thread| Timeout.timeout(20) { thread.value } }
        assert_includes [ [ hours[0], 3 ], [ hours[1], 4 ] ], @rule.reload.then { [ _1.start_time.hour, _1.capacity ] }
        assert_in_step
      end
    end
    assert_operator again, :>, 0, "the two never met"
  end

  test "a client is in the middle of buying while an admin moves the slot: the client keeps the session" do
    slot = free.last
    bought = while_held(->(hold) { buy([ slot.id ], &hold) }) { change(:update, @rule, start_time: "19:00", end_time: "20:00") }
    assert_equal :booked, bought
    assert_equal [ 1, true ], slot.reload.then { [ _1.booked_count, !_1.closed_at.nil? ] }
    assert_in_step
  end

  test "a client buys between the read and the write of a removal: the session stays, and takes nobody new" do
    slot = free.first
    writes = counting_writes(-> { assert_equal :booked, buy([ slot.id ]) }) { change(:destroy, @rule) }
    assert_equal 2, writes
    assert_not AvailabilityRule.exists?(@rule.id)
    assert_equal [ nil, slot.starts_at, true ], slot.reload.then { [ _1.rule_id, _1.rule_starts_at, !_1.closed_at.nil? ] }
    assert_in_step
  end

  test "30 clashes with a client buying 4 sessions: no deadlock, nobody without a session" do
    bought = Array.new(30) do |i|
      [ Booking, SessionSlot ].each { _1.where(provider_id: @provider.id).delete_all }
      ProviderApp::SlotGenerator.materialize_rule(@rule.reload)
      ids = free.sample(4).map(&:id)
      connected = Queue.new
      client = Thread.new { buy(ids, connected: connected) }
      connected.pop
      sleep(i % 10 * 0.002)
      change(:update, @rule, start_time: "#{10 + (i % 2)}:00", end_time: "#{11 + (i % 2)}:00")
      assert_in_step
      client.value
    end
    assert_empty bought - %i[booked refused]
    assert_operator bought.count(:booked), :>, 0
  end

  test "the hourly job adds a session while an admin removes the slot, or moves it: none is left behind" do
    job = while_held(->(hold) { hourly_job(@rule, &hold) }) { change(:update, @rule, start_time: "19:00", end_time: "20:00") }
    assert_equal :added, job
    assert_in_step
    job = while_held(->(hold) { hourly_job(@rule, &hold) }) { change(:destroy, @rule) }
    assert_equal :added, job
    assert_empty free
  end
end
