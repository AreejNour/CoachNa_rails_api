require "test_helper"

class ProviderApp::ScheduleRulesTest < ActiveSupport::TestCase
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @provider = Provider.create!(name: "Svc Trainer", kind: "trainer", status: "approved")
    @branch   = Branch.create!(provider: @provider, name: "Main", status: "active")
    @other_branch = Branch.create!(provider: @provider, name: "Zayed", status: "active")
  end

  def attrs(**o)
    { branch_id: @branch.id, coach_id: nil, kind: "private", weekday: 1, start_time: "09:00", end_time: "10:00",
      capacity: nil, audience: "mixed", note: nil, published: true }.merge(o)
  end

  def make_rule(**o)
    AvailabilityRule.create!({ provider: @provider, branch: @branch, kind: "private", weekday: 1,
                               start_time: "09:00", end_time: "10:00", published: true }.merge(o))
  end

  def api_error(status, message)
    err = assert_raises(ApiError) { yield }
    assert_equal status, err.status
    assert_equal message, err.message
  end

  test "create materializes slots for a published rule" do
    rule = ProviderApp::ScheduleRules.create!(@provider, attrs)
    assert rule.session_slots.any?
  end

  test "create makes no slots for an unpublished rule" do
    rule = ProviderApp::ScheduleRules.create!(@provider, attrs(published: false))
    assert_equal 0, rule.session_slots.count
  end

  test "academy create for an unassigned coach is 409; trainers skip the check" do
    acad = Provider.create!(name: "Acad", kind: "academy", status: "approved", sports: %w[swimming])
    main = Branch.create!(provider: acad, name: "Main", status: "active")
    zayed = Branch.create!(provider: acad, name: "Zayed", status: "active")
    sara = GymUser.create!(provider: acad, name: "Sara", phone: "+201012360001", password_hash: HASH,
                           coaches: true, status: "active")
    sara.coach_branches.create!(branch_id: main.id)

    api_error(409, "coach not at this branch") do
      ProviderApp::ScheduleRules.create!(acad, attrs(branch_id: zayed.id, coach_id: sara.id))
    end
    assert_nothing_raised { ProviderApp::ScheduleRules.create!(acad, attrs(branch_id: main.id, coach_id: sara.id)) }
    assert_nothing_raised { ProviderApp::ScheduleRules.require_assigned!(@provider, SecureRandom.uuid, @branch.id) }
  end

  test "update keeps a future booked slot and moves open slots to the new time" do
    rule = ProviderApp::ScheduleRules.create!(@provider, attrs)
    booked = rule.session_slots.order(:starts_at).first
    booked.update!(booked_count: 1)

    ProviderApp::ScheduleRules.update!(@provider, rule, attrs(start_time: "11:00", end_time: "12:00"))

    assert SessionSlot.exists?(booked.id)
    others = rule.session_slots.where.not(id: booked.id)
    assert others.any?
    assert others.all? { _1.starts_at.in_time_zone(ProviderApp::ScheduleTime::ZONE).strftime("%H:%M") == "11:00" }
  end

  test "destroy deletes future open unbooked slots and removes the rule" do
    rule = ProviderApp::ScheduleRules.create!(@provider, attrs)
    booked = rule.session_slots.order(:starts_at).first
    booked.update!(booked_count: 1)

    assert_nil ProviderApp::ScheduleRules.destroy!(@provider, rule)

    assert_not AvailabilityRule.exists?(rule.id)
    assert_equal 0, SessionSlot.where(rule_id: rule.id, booked_count: 0).count
  end

  test "destroy keeps booked and past slots (detached) and removes open future ones" do
    rule = ProviderApp::ScheduleRules.create!(@provider, attrs)
    booked = rule.session_slots.order(:starts_at).first
    booked.update!(booked_count: 1)
    past = SessionSlot.create!(rule_id: rule.id, provider_id: @provider.id, branch_id: @branch.id, kind: "private",
                               starts_at: 3.days.ago.change(hour: 9), ends_at: 3.days.ago.change(hour: 10),
                               capacity: 1, booked_count: 0, status: "open", audience: "mixed")
    open_ids = rule.session_slots.where.not(id: [booked.id, past.id]).pluck(:id)
    assert open_ids.any?

    ProviderApp::ScheduleRules.destroy!(@provider, rule)

    assert_not AvailabilityRule.exists?(rule.id)
    assert_nil booked.reload.rule_id
    assert_equal 1, booked.booked_count
    assert_equal "open", booked.status
    assert_nil past.reload.rule_id
    assert_equal 0, SessionSlot.where(id: open_ids).count
  end

  test "set_published! false purges and true regenerates; non-boolean is 400" do
    rule = ProviderApp::ScheduleRules.create!(@provider, attrs)
    assert rule.session_slots.any?

    ProviderApp::ScheduleRules.set_published!(@provider, rule, false)
    assert_equal 0, rule.session_slots.count
    assert_not rule.reload.published

    ProviderApp::ScheduleRules.set_published!(@provider, rule, true)
    assert rule.session_slots.any?

    api_error(400, "validation failed") { ProviderApp::ScheduleRules.set_published!(@provider, rule, "true") }
  end

  test "overlap_for finds a same-coach overlap at another branch" do
    a = make_rule(start_time: "10:00", end_time: "11:00")
    b = make_rule(branch: @other_branch, start_time: "10:30", end_time: "11:30")
    assert_equal b, ProviderApp::ScheduleRules.overlap_for(@provider, a)
    assert_equal a, ProviderApp::ScheduleRules.overlap_for(@provider, b)
  end

  test "overlap_for ignores touching, other coaches, other weekdays and itself" do
    a = make_rule(start_time: "10:00", end_time: "11:00")
    make_rule(start_time: "11:00", end_time: "12:00")
    make_rule(weekday: 2, start_time: "10:00", end_time: "11:00")
    sara = GymUser.create!(provider: @provider, name: "Sara", phone: "+201012360002", password_hash: HASH,
                           coaches: true, status: "active")
    make_rule(coach_id: sara.id, start_time: "10:00", end_time: "11:00")
    assert_nil ProviderApp::ScheduleRules.overlap_for(@provider, a)
  end

  test "a locked provider forces its audience on create and update" do
    @provider.update!(audience: "women")
    rule = ProviderApp::ScheduleRules.create!(@provider, attrs(audience: "mixed"))
    assert_equal "women", rule.audience
    assert rule.session_slots.all? { |s| s.audience == "women" }

    ProviderApp::ScheduleRules.update!(@provider, rule, attrs(audience: "men"))
    assert_equal "women", rule.reload.audience
  end

  test "a mixed provider keeps the requested audience" do
    rule = ProviderApp::ScheduleRules.create!(@provider, attrs(audience: "men"))
    assert_equal "men", rule.audience
  end
end
