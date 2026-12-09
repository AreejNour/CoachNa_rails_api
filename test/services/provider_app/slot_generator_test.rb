require "test_helper"

class ProviderApp::SlotGeneratorTest < ActiveSupport::TestCase
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "approved")
    @branch   = Branch.create!(provider: @provider, name: "Branch", status: "active")
  end

  def rule(**attrs)
    AvailabilityRule.create!({
      provider: @provider, branch: @branch, kind: "private",
      weekday: 1, start_time: "09:00", end_time: "10:00", published: true
    }.merge(attrs))
  end

  test "unpublished rule generates no slots" do
    r = rule(published: false)
    ProviderApp::SlotGenerator.materialize_rule(r)
    assert_equal 0, r.session_slots.count
  end

  test "published weekly rule generates one slot per matching weekday with capacity 1 and open status" do
    r = rule(weekday: 1) # Monday
    ProviderApp::SlotGenerator.materialize_rule(r)

    slots = r.session_slots.reload
    assert slots.count >= 7 # ~8 Mondays in 8 weeks
    slots.each do |s|
      assert_equal 1, s.capacity
      assert_equal "open", s.status
      assert_equal 1, s.starts_at.wday
    end
  end

  test "generated slots copy the rule's audience" do
    r = rule(audience: "kids")
    ProviderApp::SlotGenerator.materialize_rule(r)
    assert r.session_slots.count.positive?
    assert r.session_slots.all? { |s| s.audience == "kids" }
  end

  test "regeneration after an audience change keeps booked slots on the old audience" do
    r = rule(audience: "women")
    booked = SessionSlot.create!(provider: @provider, branch: @branch, rule: r, kind: "private", audience: "women",
                                 starts_at: 4.days.from_now, ends_at: 4.days.from_now + 1.hour, capacity: 1, booked_count: 1, status: "open")
    ProviderApp::SlotGenerator.materialize_rule(r)

    ProviderApp::SlotGenerator.purge_future_open(r)
    r.update!(audience: "men")
    ProviderApp::SlotGenerator.materialize_rule(r)

    assert_equal "women", booked.reload.audience
    others = r.session_slots.where.not(id: booked.id)
    assert others.count.positive?
    assert others.all? { |s| s.audience == "men" }
  end

  test "group rule uses the rule capacity" do
    r = rule(kind: "group", capacity: 12)
    ProviderApp::SlotGenerator.materialize_rule(r)
    assert r.session_slots.count.positive?
    assert r.session_slots.all? { |s| s.capacity == 12 }
  end

  test "materialize_rule is idempotent" do
    r = rule
    ProviderApp::SlotGenerator.materialize_rule(r)
    first = r.session_slots.count
    ProviderApp::SlotGenerator.materialize_rule(r)
    assert_equal first, r.session_slots.reload.count
  end

  test "purge_future_open deletes future open unbooked slots but keeps booked, cancelled and past" do
    r = rule
    future_open   = SessionSlot.create!(provider: @provider, branch: @branch, rule: r, kind: "private", starts_at: 3.days.from_now, ends_at: 3.days.from_now + 1.hour, capacity: 1, booked_count: 0, status: "open")
    future_booked = SessionSlot.create!(provider: @provider, branch: @branch, rule: r, kind: "private", starts_at: 4.days.from_now, ends_at: 4.days.from_now + 1.hour, capacity: 1, booked_count: 1, status: "open")
    cancelled     = SessionSlot.create!(provider: @provider, branch: @branch, rule: r, kind: "private", starts_at: 5.days.from_now, ends_at: 5.days.from_now + 1.hour, capacity: 1, booked_count: 0, status: "cancelled")
    past_open     = SessionSlot.create!(provider: @provider, branch: @branch, rule: r, kind: "private", starts_at: 3.days.ago, ends_at: 3.days.ago + 1.hour, capacity: 1, booked_count: 0, status: "open")

    ProviderApp::SlotGenerator.purge_future_open(r)

    assert_not SessionSlot.exists?(future_open.id)
    assert SessionSlot.exists?(future_booked.id)
    assert SessionSlot.exists?(cancelled.id)
    assert SessionSlot.exists?(past_open.id)
  end
end
