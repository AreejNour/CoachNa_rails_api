require "test_helper"

class SessionSlotTest < ActiveSupport::TestCase
  setup do
    @provider = Provider.create!(name: "Test Trainer", kind: "trainer", status: "approved")
    @branch   = Branch.create!(provider: @provider, name: "Branch", status: "active")
  end

  def build_slot(**attrs)
    SessionSlot.create!({ sport_id: sport_id("swimming"),
      provider: @provider, branch: @branch, kind: "private",
      starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour,
      capacity: 1
    }.merge(attrs))
  end

  test "open scope excludes cancelled slots" do
    open      = build_slot(status: "open")
    cancelled = build_slot(status: "cancelled")

    assert_includes SessionSlot.open, open
    assert_not_includes SessionSlot.open, cancelled
  end

  test "upcoming scope excludes past slots" do
    future = build_slot(starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour)
    past   = build_slot(starts_at: 2.days.ago,       ends_at: 2.days.ago + 1.hour)

    assert_includes SessionSlot.upcoming, future
    assert_not_includes SessionSlot.upcoming, past
  end
end
