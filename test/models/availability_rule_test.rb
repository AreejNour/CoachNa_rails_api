require "test_helper"

class AvailabilityRuleTest < ActiveSupport::TestCase
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "approved")
    @branch   = Branch.create!(provider: @provider, name: "Branch", status: "active")
  end

  def build_rule(**attrs)
    AvailabilityRule.create!({
      provider: @provider, branch: @branch, kind: "private",
      weekday: 1, start_time: "09:00", end_time: "10:00", published: true
    }.merge(attrs))
  end

  test "destroying a rule destroys its session slots" do
    rule = build_rule
    slot = SessionSlot.create!(
      provider: @provider, branch: @branch, rule: rule, kind: "private",
      starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 1
    )

    rule.destroy!

    assert_not SessionSlot.exists?(slot.id)
  end

  test "branch rejects an invalid session_minutes and accepts a valid one" do
    assert_raises(ActiveRecord::RecordInvalid) do
      Branch.create!(provider: @provider, name: "Bad", status: "active", session_minutes: 25)
    end
    assert Branch.create!(provider: @provider, name: "Good", status: "active", session_minutes: 45).persisted?
  end
end
