require "test_helper"
require "support/weekly_times"

class ProviderApp::WeeklyTimesMapperTest < ActiveSupport::TestCase
  include WeeklyTimes

  setup do
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
  end

  def rows(**sent)
    input = read_input(**sent)
    week = load_week(times: input.time_ids)
    assert_no_trips do
      allowed = ProviderApp::AcademyService.new(week).allowed
      times = ProviderApp::WeeklyTimeService.new(week).plan(input, allowed: allowed, hours_taken: [])
      ProviderApp::WeeklyTimesMapper.call(week, times, ProviderApp::SessionService.new(week).follow(times.steps))
    end
  end

  test "new rows have every required column, and the times they were made at" do
    rows = rows(week: ask_week(minutes: 30), groups: [ ask_group(at: "09:05", to: "10:00") ])
    assert_equal({ id: @main.id, session_minutes: 30 }, rows.branch)
    time, session = rows.insert_times.sole, rows.insert_sessions.first
    { AvailabilityRule => time, SessionSlot => session }.each do |model, row|
      required = model.columns.reject { _1.null || _1.default || _1.default_function }.map(&:name)
      assert_empty required - row.compact.keys.map(&:to_s), model.name
      assert_empty row.keys.map(&:to_s) - model.column_names
    end
    assert_equal [ "09:05", "10:00", Time.current, Time.current ], time.values_at(:start_time, :end_time, :created_at, :updated_at)
    assert_equal [ time[:id], @provider.id, 0 ], session.values_at(:rule_id, :provider_id, :booked_count)
  end

  test "rows that change or go carry the version they were read with" do
    changes, goes = weekly_with_sessions, weekly_with_sessions(weekday: 1)
    book(coming(goes).first)
    versions = load_context.versions
    rows = rows(groups: [ ask_group([ 0 ], of: [ changes, goes ], at: "19:00", to: "20:00") ])
    assert_equal [ [ changes.id, versions[changes.id] ] ], rows.update_times.map { _1.values_at(:id, :version) }
    assert_equal [ { id: goes.id, version: versions[goes.id] } ], rows.delete_times
    (rows.delete_sessions + rows.update_sessions).each { assert_equal versions.fetch(_1[:id]), _1[:version] }
    assert_equal 15, rows.delete_sessions.size
  end

  test "a kept session of a deleted time is changed like any other, and is among those we knew of" do
    goes = weekly_with_sessions
    slots = coming(goes)
    book(slots.first)
    rows = rows(groups: [ ask_group([], of: [ goes ]) ])
    kept = rows.update_sessions.sole
    assert_equal [ slots.first.id, nil, slots.first.starts_at ], kept.values_at(:id, :rule_id, :rule_starts_at)
    assert_equal slots.map(&:id).sort, rows.loaded_session_ids.sort
  end

  test "nothing changed: no rows" do
    group = weekly_with_sessions
    rows = rows(groups: [ ask_group(of: [ group ]) ])
    assert_empty rows.to_h.except(:now, :loaded_session_ids).values.reject(&:blank?)
  end
end
