require "test_helper"
require "support/weekly_times"

class ProviderApp::WeeklyTimesWriterTest < ActiveSupport::TestCase
  include WeeklyTimes

  Writer = ProviderApp::WeeklyTimesWriter

  setup do
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
    @rule = weekly_with_sessions
    @slots = coming(@rule)
    @versions = load_context.versions
  end

  def write(**rows)
    none = ProviderApp::WeeklyTimesMapper::Rows.members.to_h { [ _1, [] ] }
    trips { Writer.save!(ProviderApp::WeeklyTimesMapper::Rows.new(**none, now: Time.current, branch: nil, **rows)) }
  end

  def read(row) = { id: row.id, version: @versions.fetch(row.id) }
  def time_row(rule, **changes) = rule.attributes.symbolize_keys.slice(*Writer::TIME_COLUMNS.keys).merge(start_time: "17:00", end_time: "18:00", **changes)
  def session_row(slot, **changes) = slot.attributes.symbolize_keys.slice(*Writer::SESSION_COLUMNS.keys).merge(changes)
  def stamps = { created_at: Time.current, updated_at: Time.current }
  def new_session(rule_id, starts_at) = { id: SecureRandom.uuid, provider_id: @provider.id, kind: "group", starts_at: starts_at, booked_count: 0, **session_row(@slots[0], rule_id: rule_id, ends_at: starts_at + 1.hour), **stamps }
  def new_time = { id: SecureRandom.uuid, provider_id: @provider.id, kind: "group", **time_row(@rule), **stamps }

  test "nothing to save: not one trip" do
    assert_empty write
  end

  test "the lock comes first, and names only the sessions that change or go" do
    change, go = @slots.first(2)
    sent = write(update_sessions: [ read(change).merge(session_row(change, capacity: 3)) ], delete_sessions: [ read(go) ])
    locks = sent.grep(/FOR UPDATE/)
    assert_equal 1, locks.size
    assert_equal locks.first, sent.reject { _1.start_with?("SAVEPOINT") }.first
    assert_match(/ORDER BY id FOR UPDATE/, locks.first)
    assert_equal [ change.id, go.id ].sort, locks.first.scan(/\h{8}-\h{4}-\h{4}-\h{4}-\h{12}/).sort
    assert_equal 3, change.reload.capacity
    assert_not SessionSlot.exists?(go.id)
  end

  test "only adding locks nothing" do
    sent = write(insert_times: [ time = new_time ], insert_sessions: [ new_session(time[:id], 2.days.from_now) ])
    assert_empty sent.grep(/FOR (UPDATE|SHARE|NO KEY)/)
    assert_equal 1, SessionSlot.where(rule_id: time[:id]).count
  end

  test "200 rows take as many trips as one" do
    one, many = [ 1, 200 ].map do |count|
      time = new_time
      write(insert_times: [ time ], insert_sessions: Array.new(count) { new_session(time[:id], (2 + _1).days.from_now) })
      write(delete_sessions: SessionSlot.where(rule_id: time[:id]).pluck(:id, Arel.sql("xmin::text")).map { |id, version| { id: id, version: version } }).size
    end
    assert_equal one, many
  end

  test "every column of a changed row is saved, with nothing else touched" do
    values = { branch_id: @zayed.id, coach_id: nil, rule_id: nil, rule_starts_at: 3.days.from_now, kind: "private", ends_at: 4.days.from_now, capacity: 3, status: "cancelled", cancelled_at: Time.current,
               closed_at: 1.minute.ago, audience: "kids", sport_id: sport_id("padel") }
    write(update_sessions: [ read(@slots[0]).merge(values) ])
    after = SessionSlot.find(@slots[0].id)
    assert_equal values, after.attributes.symbolize_keys.slice(*values.keys)
    assert_equal @slots[0].attributes.except(*values.keys.map(&:to_s), "updated_at"), after.attributes.except(*values.keys.map(&:to_s), "updated_at")

    # C (0134): member seats only on a group-only time, so the private time keeps none.
    values = { branch_id: @zayed.id, coach_id: nil, kind: "private", weekday: 3, capacity: 5, member_seats: 0, audience: "women", sport_id: sport_id("padel"), published: false, note: "x", start_time: "09:05", end_time: "10:15" }
    write(update_times: [ read(@rule).merge(values) ], loaded_session_ids: @slots.map(&:id))
    after = AvailabilityRule.find(@rule.id)
    assert_equal values.except(:start_time, :end_time), after.attributes.symbolize_keys.slice(*values.except(:start_time, :end_time).keys)
    assert_equal %w[09:05 10:15], [ after.start_time, after.end_time ].map { _1.strftime("%H:%M") }
  end

  test "the branch's session length" do
    write(branch: { id: @main.id, session_minutes: 45 })
    assert_equal [ 45, 60 ], [ @main.reload.session_minutes, @zayed.reload.session_minutes ]
  end

  def assert_changed_and_nothing_saved(**rows)
    before = [ AvailabilityRule.order(:id).map(&:attributes), SessionSlot.order(:id).map(&:attributes), Branch.order(:id).map(&:attributes) ]
    assert_raises(Writer::Changed) { write(branch: { id: @main.id, session_minutes: 45 }, insert_times: [ new_time ], **rows) }
    assert_equal before, [ AvailabilityRule.order(:id).map(&:attributes), SessionSlot.order(:id).map(&:attributes), Branch.order(:id).map(&:attributes) ]
  end

  test "a session somebody changed after we read it: nothing is saved" do
    @slots[0].update!(booked_count: 1)
    assert_changed_and_nothing_saved(delete_sessions: [ read(@slots[0]), read(@slots[1]) ])
    assert_changed_and_nothing_saved(update_sessions: [ read(@slots[0]), read(@slots[1]) ].zip(@slots).map { |row, slot| row.merge(session_row(slot, capacity: 2)) })
  end

  test "a weekly time somebody changed after we read it: nothing is saved" do
    @rule.update!(note: "new")
    assert_changed_and_nothing_saved(delete_times: [ read(@rule) ], loaded_session_ids: @slots.map(&:id))
    assert_changed_and_nothing_saved(update_times: [ read(@rule).merge(time_row(@rule, weekday: 4)) ], loaded_session_ids: @slots.map(&:id))
  end

  test "a coming session added after we read (the hourly job): nothing is saved" do
    session(@rule, at: 30.days.from_now)
    assert_changed_and_nothing_saved(delete_times: [ read(@rule) ], loaded_session_ids: @slots.map(&:id))
    assert_changed_and_nothing_saved(update_times: [ read(@rule).merge(time_row(@rule, weekday: 4)) ], loaded_session_ids: @slots.map(&:id))
  end

  test "past sessions leave a deleted time and keep the date they had, also when no session was loaded" do
    SessionSlot.where(rule_id: @rule.id).delete_all
    past = session(@rule, at: 9.days.ago)
    moved = session(@rule, at: 8.days.ago, rule_starts_at: 10.days.ago)
    write(delete_times: [ read(@rule) ])
    assert_equal [ [ nil, 9.days.ago ], [ nil, 10.days.ago ] ], [ past, moved ].map { _1.reload.attributes.values_at("rule_id", "rule_starts_at") }
  end

  test "a start that is there already is skipped, not an error" do
    write(insert_sessions: [ new_session(@rule.id, @slots[0].starts_at), new_session(@rule.id, 90.days.from_now) ])
    assert_equal 9, SessionSlot.where(rule_id: @rule.id).count
  end
end
