require "test_helper"
require "support/admin_weekly_times"

# C Task 1: the admin's weekly-time form can leave a time open (client chooses private or group; several audiences, the first
# booking decides). Only once migration 0134 is in.
class Admin::OpenTimesAdminTest < ActiveSupport::TestCase
  include AdminWeeklyTimes

  setup do
    travel_to ZONE.local(2026, 12, 1, 12, 0)
    make_place
  end

  def sessions_of(rule) = SessionSlot.uncached { SessionSlot.where(rule_id: rule.id, status: "open").order(:starts_at, :place).to_a }

  # Sets plan (2026-12-24): several sessions at once are a set now, made in the coach app; the form's at_once is always 1.
  test "client chooses, two audiences: undecided sessions; back to fixed: decided again; more than one at once is refused" do
    assert_raises(ApiError) { read_form(capacity: "6", at_once: "2") }
    change(:create, capacity: "6", client_chooses: "1", open_audiences: %w[women men], at_once: "1")
    rule = AvailabilityRule.where(provider_id: @provider.id).sole
    assert_equal [ %w[private group], %w[women men], 1, 6 ], [ rule.kinds, rule.audiences, rule.at_once, rule.group_size ]
    assert_equal 8, sessions_of(rule).size
    assert_equal [ [ nil, nil, 0 ] ], sessions_of(rule).map { [ _1.kind, _1.audience, _1.capacity ] }.uniq

    change(:update, rule, client_chooses: "0", open_audiences: [ "" ], at_once: "1", capacity: "8", audience: "mixed")
    rule.reload
    assert_equal [ %w[group], %w[mixed], 1 ], [ rule.kinds, rule.audiences, rule.at_once ]
    assert_equal [ [ "group", "mixed", 8, 1 ] ], sessions_of(rule).map { [ _1.kind, _1.audience, _1.capacity, _1.place ] }.uniq
    assert_equal 8, sessions_of(rule).size
  end

  test "member seats with client chooses, and a women-only pool open on who it is for, are refused" do
    assert_raises(ApiError) { read_form(member_seats: "2", client_chooses: "1", at_once: "1") }
    assert_raises(ApiError) { read_form(audience: "women_pool", open_audiences: %w[women men], at_once: "1") }
  end

  test "a form without the open part keeps what the time allows" do
    change(:create, capacity: "6", open_audiences: %w[women men], at_once: "1")
    rule = AvailabilityRule.where(provider_id: @provider.id).sole
    change(:update, rule, note: "kept")
    assert_equal [ %w[women men], "kept" ], rule.reload.then { [ _1.audiences, _1.note ] }
  end
end
