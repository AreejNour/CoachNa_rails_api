require "test_helper"
require "support/weekly_times_races"

# A4 review fix 3: changing who an academy's timetable belongs to and its first academy-wide save at the same moment, on real
# connections. Whichever goes first, the academy never ends with weekly times that belong to the other mode.
class ProviderApp::ScheduleByRacesTest < ActiveSupport::TestCase
  include WeeklyTimesRaces

  setup { @provider.update_columns(schedule_by: "academy") }

  def wide_input = ProviderApp::WeeklyTimesInputValidator.call!(
    ActionController::Parameters.new(scope: "academy", groups: [ { ruleIds: [], weekdays: [ 0 ], startTime: "10:00", endTime: "11:00", audience: "mixed",
                                                                  seats: 6, memberSeats: 0, sport: "swimming" } ]).permit!, schedule_by: "academy")
  def switch_to(choice) = ProviderApp::SaveScheduleByOrchestrator.call(provider_id: @provider.id, input: ProviderApp::ScheduleByInputValidator::Input.new(schedule_by: choice))
  def times = AvailabilityRule.uncached { AvailabilityRule.where(provider_id: @provider.id).count }
  def schedule_by = Provider.uncached { Provider.find(@provider.id).schedule_by }

  # Runs `work` in a thread while `db` holds its transaction; lets go after a moment. Returns [the thread's error, whether it waited].
  def while_held(db, &work)
    done = Queue.new
    thread = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        work.call
        done << nil
      rescue StandardError => e
        done << e
      end
    end
    sleep 0.4
    waited = done.empty?
    db.exec("COMMIT")
    thread.join(10)
    [ done.pop, waited ]
  end

  test "the first academy-wide save holds the academy: a switch to per coach waits, then is refused (times ahead now)" do
    elsewhere do |db|
      db.exec("BEGIN")
      # What the save does: the academy row FOR NO KEY UPDATE (lock_place), then its times and sessions.
      db.exec_params("SELECT id FROM providers WHERE id = $1 FOR NO KEY UPDATE", [ @provider.id ])
      rule = db.exec_params(<<~SQL, [ @provider.id, @main.id, sport_id("swimming") ]).first["id"]
        INSERT INTO availability_rules (provider_id, branch_id, kind, weekday, start_time, end_time, capacity, published, audience, sport_id, created_at, updated_at)
        VALUES ($1, $2, 'group', 0, '10:00', '11:00', 6, true, 'mixed', $3, now(), now()) RETURNING id
      SQL
      db.exec_params(<<~SQL, [ @provider.id, @main.id, rule, sport_id("swimming") ])
        INSERT INTO session_slots (provider_id, branch_id, rule_id, kind, starts_at, ends_at, capacity, audience, sport_id, created_at, updated_at)
        VALUES ($1, $2, $3, 'group', now() + interval '3 days', now() + interval '3 days 1 hour', 6, 'mixed', $4, now(), now())
      SQL
      error, waited = while_held(db) { switch_to("coach") }
      assert waited, "the switch must wait for the save"
      assert_kind_of ApiError, error
      assert_equal [ 409, "Remove your weekly times first." ], [ error.status, error.message ]
    end
    assert_equal "academy", schedule_by
  end

  test "a switch to per coach first: the academy-wide save waits, then is refused and saves nothing" do
    elsewhere do |db|
      db.exec("BEGIN")
      db.exec_params("UPDATE providers SET schedule_by = 'coach', updated_at = now() WHERE id = $1", [ @provider.id ])
      error, waited = while_held(db) do
        ProviderApp::SaveWeeklyTimesOrchestrator.call(provider: Provider.find(@provider.id), user: @owner, input: wide_input)
      end
      assert waited, "the save must wait for the switch"
      assert_kind_of ApiError, error
      assert_equal 409, error.status
    end
    assert_equal 0, times
    assert_equal "coach", schedule_by
  end
end
