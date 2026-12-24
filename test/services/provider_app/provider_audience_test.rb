require "test_helper"

class ProviderApp::ProviderAudienceTest < ActiveSupport::TestCase
  setup do
    @provider = Provider.create!(name: "Aud Academy", kind: "academy", status: "approved")
    @branch = Branch.create!(provider: @provider, name: "Main", status: "active")
  end

  def make_rule(**o)
    AvailabilityRule.create!({ sport_id: sport_id("swimming"), provider: @provider, branch: @branch, kind: "private", weekday: 1,
                               start_time: "09:00", end_time: "10:00", published: true, audience: "mixed" }.merge(o))
  end

  def make_slot(**o)
    SessionSlot.create!({ sport_id: sport_id("swimming"), provider: @provider, branch: @branch, kind: "private", starts_at: 3.days.from_now,
                          ends_at: 3.days.from_now + 1.hour, capacity: 1, booked_count: 0, status: "open",
                          audience: "mixed" }.merge(o))
  end

  test "set! to women rewrites every rule and regenerates open slots" do
    published = make_rule
    ProviderApp::SlotGenerator.materialize_rule(published)
    unpublished = make_rule(weekday: 2, published: false, audience: "men")

    ProviderApp::ProviderAudience.set!(@provider, "women")

    assert_equal "women", @provider.reload.audience
    assert_equal "women", published.reload.audience
    assert_equal "women", unpublished.reload.audience
    slots = published.session_slots.where("starts_at > ?", Time.current)
    assert slots.any?
    assert slots.all? { |s| s.audience == "women" }
    assert_equal 0, unpublished.session_slots.where("starts_at > ?", Time.current).count
  end

  test "set! reaches an empty rule slot handed to another coach and keeps its coach" do
    rule = make_rule
    coach = GymUser.create!(provider: @provider, name: "Omar", phone: "+201012370333", status: "active")
    handed = make_slot(rule_id: rule.id, coach_id: coach.id, coach_changed_at: Time.current)

    ProviderApp::ProviderAudience.set!(@provider, "women")

    handed.reload
    assert_equal "women", handed.audience
    assert_equal coach.id, handed.coach_id
  end

  test "set! reaches empty moved rule slots at their new time" do
    rule = make_rule
    moved_at = 4.days.from_now.change(hour: 15, min: 0)
    moved = make_slot(rule_id: rule.id, starts_at: moved_at, ends_at: moved_at + 1.hour, rescheduled_at: Time.current)

    ProviderApp::ProviderAudience.set!(@provider, "women")

    assert SessionSlot.exists?(moved.id)
    moved.reload
    assert_equal moved_at.to_i, moved.starts_at.to_i
    assert_equal "women", moved.audience
  end

  test "set! keeps booked slots as they were" do
    rule = make_rule
    booked = make_slot(rule_id: rule.id, booked_count: 1)

    ProviderApp::ProviderAudience.set!(@provider, "kids")

    assert SessionSlot.exists?(booked.id)
    assert_equal "mixed", booked.reload.audience
  end

  test "set! updates future unbooked one-off slots, not past or booked ones" do
    open_one = make_slot
    booked_one = make_slot(booked_count: 1)
    past_one = make_slot(starts_at: 3.days.ago, ends_at: 3.days.ago + 1.hour)

    ProviderApp::ProviderAudience.set!(@provider, "men")

    assert_equal "men", open_one.reload.audience
    assert_equal "mixed", booked_one.reload.audience
    assert_equal "mixed", past_one.reload.audience
  end

  test "set! to mixed changes no rule or slot" do
    rule = make_rule(audience: "women")
    slot = make_slot(audience: "women")

    ProviderApp::ProviderAudience.set!(@provider, "mixed")

    assert_equal "mixed", @provider.reload.audience
    assert_equal "women", rule.reload.audience
    assert_equal "women", slot.reload.audience
  end

  test "set! rejects unknown audience" do
    assert_raises(ApiError) { ProviderApp::ProviderAudience.set!(@provider, "teens") }
    assert_equal "mixed", @provider.reload.audience
  end

  test "for_session forces the only type, else takes the one asked for" do
    @provider.update!(audience: "kids")
    assert_equal "kids", ProviderApp::ProviderAudience.for_session(@provider, "mixed")
    @provider.update!(audience: "mixed")
    assert_equal "women", ProviderApp::ProviderAudience.for_session(@provider, "women")
  end

  test "several types: for_session refuses one that is not offered" do
    @provider.update!(audiences: %w[women kids])
    assert_equal "kids", ProviderApp::ProviderAudience.for_session(@provider, "kids")
    error = assert_raises(ApiError) { ProviderApp::ProviderAudience.for_session(@provider, "mixed") }
    assert_equal "audience not offered", error.message
    assert_equal "women", ProviderApp::ProviderAudience.default_for(@provider)
  end

  test "removing a type moves only its rules and empty sessions, to the first type left" do
    kids_rule = make_rule(audience: "kids")
    men_rule = make_rule(weekday: 2, audience: "men")
    [ kids_rule, men_rule ].each { ProviderApp::SlotGenerator.materialize_rule(_1) }
    kids_slots = kids_rule.session_slots.order(:starts_at).pluck(:id)
    men_one_off = make_slot(audience: "men")
    men_booked = make_slot(kind: "group", capacity: 12, booked_count: 2, audience: "men")
    kids_booked = make_slot(kind: "group", capacity: 12, booked_count: 2, audience: "kids")

    ProviderApp::ProviderAudience.set!(@provider, %w[kids women])

    assert_equal %w[women kids], @provider.reload.audiences
    assert_equal %w[kids women], [ kids_rule.reload.audience, men_rule.reload.audience ]
    assert_equal kids_slots, kids_rule.session_slots.order(:starts_at).pluck(:id)
    assert_equal [ "women" ], men_rule.session_slots.distinct.pluck(:audience)
    assert_equal "women", men_one_off.reload.audience
    assert_equal [ "men", 12, true ], [ men_booked.reload.audience, men_booked.capacity, men_booked.closed? ]
    assert_equal [ "kids", 12, false ], [ kids_booked.reload.audience, kids_booked.capacity, kids_booked.closed? ]
  end

  test "adding a type changes no session" do
    @provider.update!(audiences: %w[women])
    rule = make_rule(audience: "women")
    ProviderApp::ProviderAudience.set!(@provider, %w[women mixed])
    assert_equal "women", rule.reload.audience
  end

  test "an empty or unknown list is refused" do
    [ [], %w[women teens], nil ].each { |v| assert_raises(ApiError) { ProviderApp::ProviderAudience.set!(@provider, v) } }
    assert_equal Provider::AUDIENCES, @provider.reload.audiences
  end

  test "set! closes upcoming non-matching booked slots to new bookings" do
    booked = make_slot(kind: "group", capacity: 12, booked_count: 1)
    matching = make_slot(kind: "group", capacity: 12, booked_count: 1, audience: "women")
    past = make_slot(kind: "group", capacity: 12, booked_count: 1, starts_at: 3.days.ago, ends_at: 3.days.ago + 1.hour)

    ProviderApp::ProviderAudience.set!(@provider, "women")

    assert_equal [ "mixed", 12, true ], [ booked.reload.audience, booked.capacity, booked.closed? ]
    assert_equal [ 12, false ], [ matching.reload.capacity, matching.closed? ]
    assert_equal [ 12, false ], [ past.reload.capacity, past.closed? ]
  end

  test "set! to mixed closes nothing" do
    slot = make_slot(kind: "group", capacity: 12, booked_count: 1, audience: "women")
    ProviderApp::ProviderAudience.set!(@provider, "mixed")
    assert_equal [ 12, false ], [ slot.reload.capacity, slot.closed? ]
  end
end
