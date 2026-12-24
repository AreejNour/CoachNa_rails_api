require "test_helper"

class ProviderApp::CoachBranchesTest < ActiveSupport::TestCase
  CB = ProviderApp::CoachBranches

  setup do
    @provider = Provider.create!(name: "Acad", kind: "academy", status: "approved")
    @main = Branch.create!(provider: @provider, name: "Main", status: "active")
    @zayed = Branch.create!(provider: @provider, name: "Zayed", status: "active")
    @hidden = Branch.create!(provider: @provider, name: "Old", status: "hidden")
    @owner = GymUser.create!(provider: @provider, name: "O", phone: "+201000000001", is_owner: true, status: "active")
    @coach = GymUser.create!(provider: @provider, name: "C", phone: "+201000000002", status: "active")
  end

  def invalid?(value)
    CB.parse(value, provider: @provider)
    false
  rescue ApiError => e
    e.status == 400
  end

  def rule(coach, branch = @main)
    AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @provider, branch: branch, coach: coach, kind: "group", weekday: 1,
                             start_time: "10:00", end_time: "11:00", capacity: 5, published: false)
  end

  def slot(coach, starts_at, status: "open", booked: 0)
    SessionSlot.create!(sport_id: sport_id("swimming"), provider: @provider, branch: @main, coach: coach, kind: "group", starts_at: starts_at,
                        ends_at: starts_at + 1.hour, capacity: 5, booked_count: booked, status: status)
  end

  test "parse rejects bad values and accepts []" do
    other = Branch.create!(provider: Provider.create!(name: "X", kind: "academy", status: "approved"), name: "B")
    assert invalid?("nope")
    assert invalid?([ SecureRandom.uuid ])
    assert invalid?([ other.id ])
    assert invalid?([ @hidden.id ])
    assert invalid?([ @main.id, @main.id ])
    assert_equal [], CB.parse([], provider: @provider)
    assert_equal [ @main.id ], CB.parse([ @main.id ], provider: @provider)
  end

  test "slots_at? sees weekly rules, future live slots only" do
    assert_not CB.slots_at?(@coach, @main.id, provider: @provider)
    rule(@coach)
    assert CB.slots_at?(@coach, @main.id, provider: @provider)
    assert_not CB.slots_at?(@coach, @zayed.id, provider: @provider)
  end

  test "slots_at? counts a future booked slot, not past or cancelled ones" do
    slot(@coach, 2.days.ago, booked: 1)
    slot(@coach, 2.days.from_now, status: "cancelled")
    assert_not CB.slots_at?(@coach, @main.id, provider: @provider)
    slot(@coach, 2.days.from_now, booked: 1)
    assert CB.slots_at?(@coach, @main.id, provider: @provider)
  end

  # A4: at an academy a row with no coach is nobody's yet; the owner's own carry the owner's id.
  test "slots_at? counts the owner's own rows, not rows with no coach" do
    rule(nil)
    assert_not CB.slots_at?(@owner, @main.id, provider: @provider)
    assert_not CB.slots_at?(@coach, @main.id, provider: @provider)
    rule(@owner)
    assert CB.slots_at?(@owner, @main.id, provider: @provider)
  end

  test "assign! keeps hidden-branch assignments" do
    @coach.coach_branches.create!(branch: @hidden)
    CB.assign!(@coach, [ @main.id ], provider: @provider)
    assert_equal [ @hidden.id, @main.id ].sort, @coach.coach_branches.pluck(:branch_id).sort
    CB.assign!(@coach, [ @zayed.id ], provider: @provider)
    assert_equal [ @hidden.id, @zayed.id ].sort, @coach.coach_branches.reload.pluck(:branch_id).sort
  end

  test "assigned? resolves nil to the owner" do
    @owner.coach_branches.create!(branch: @main)
    assert CB.assigned?(nil, @main.id, provider: @provider)
    assert_not CB.assigned?(nil, @zayed.id, provider: @provider)
  end

  def only_branch_academy(kind: "academy")
    provider = Provider.create!(name: "Late #{kind}", kind: kind, status: "approved")
    phone = -> { format("+2010777%05d", SecureRandom.random_number(100_000)) }
    owner = give_sports(GymUser.create!(provider: provider, name: "Owner", phone: phone.call, is_owner: true, status: "active", coaches: true), "football")
    coach = give_sports(GymUser.create!(provider: provider, name: "Sara", phone: phone.call, status: "invited"), "padel")
    [ provider, owner, coach ]
  end

  test "assign_only! links everyone who coaches and has no open branch to the only one" do
    provider, owner, coach = only_branch_academy
    hidden = Branch.create!(provider: provider, name: "Old", status: "hidden")
    coach.coach_branches.create!(branch: hidden)
    idle = GymUser.create!(provider: provider, name: "Gone", phone: "+201077799999", status: "removed")
    only = Branch.create!(provider: provider, name: "First", status: "active")

    2.times { ProviderApp::CoachBranches.assign_only!(provider) }

    assert_equal [ only.id ], owner.coach_branches.pluck(:branch_id)
    assert_equal [ hidden.id, only.id ].sort, coach.coach_branches.pluck(:branch_id).sort
    assert_empty idle.coach_branches
  end

  test "assign_only! leaves the choice with several branches, and leaves gyms alone" do
    provider, owner, = only_branch_academy
    2.times { |i| Branch.create!(provider: provider, name: "B#{i}", status: "active") }
    ProviderApp::CoachBranches.assign_only!(provider)
    assert_empty owner.coach_branches

    gym, gym_owner, = only_branch_academy(kind: "gym")
    Branch.create!(provider: gym, name: "Gym", status: "active")
    ProviderApp::CoachBranches.assign_only!(gym)
    assert_empty gym_owner.coach_branches
  end
end
