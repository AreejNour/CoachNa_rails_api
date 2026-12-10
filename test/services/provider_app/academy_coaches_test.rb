require "test_helper"

class ProviderApp::AcademyCoachesTest < ActiveSupport::TestCase
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze
  Service = ProviderApp::AcademyCoaches

  setup do
    @academy = Provider.create!(name: "Acad", kind: "academy", status: "approved", sports: [])
    @main = Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201088770001",
                             password_hash: HASH, is_owner: true, status: "active")
  end

  def add(phone: "+201011112222", sports: %w[swimming], **opts)
    Service.add!(@academy, name: " Sara ", phone: phone, sports: sports, **opts)
  end

  def assert_api_error(status, message = nil)
    error = assert_raises(ApiError) { yield }
    assert_equal status, error.status
    assert_equal message, error.message if message
  end

  test "add creates an invited coach with sports and the only branch assigned" do
    coach = add

    assert_equal [ "Sara", "+201011112222", "invited", %w[swimming], true, false ],
                 [ coach.name, coach.phone, coach.status, coach.sports, coach.coaches, coach.is_owner ]
    assert_nil coach.password_hash
    assert_equal [ @main.id ], coach.coach_branches.pluck(:branch_id)
  end

  test "add with two active branches and no branch ids is a 400" do
    Branch.create!(provider: @academy, name: "Zayed", status: "active")

    assert_api_error(400) { add }
  end

  test "add with an explicit branch" do
    zayed = Branch.create!(provider: @academy, name: "Zayed", status: "active")

    coach = add(branch_ids: [ zayed.id ])

    assert_equal [ zayed.id ], coach.coach_branches.pluck(:branch_id)
  end

  test "add refuses a phone used by a nutrition coach or a current member" do
    Coach.create!(full_name: "Nut", phone: "+201011112222", password_hash: "h", status: "approved")
    assert_api_error(409, "phone already registered") { add }
    assert_api_error(409, "phone already registered") { add(phone: @owner.phone) }
  end

  test "re-adding a removed coach's phone reuses the row" do
    coach = add
    Service.remove!(@academy, coach)
    coach.reload.update!(password_hash: HASH)

    again = add

    assert_equal coach.id, again.id
    assert_equal "invited", again.status
    assert_nil again.reload.password_hash
  end

  test "add with sports is refused when the academy has a sport" do
    @academy.update!(sports: %w[tennis])

    assert_api_error(409, "academy sport set") { add }
    assert_equal "invited", add(sports: []).status
  end

  test "update changes name, sports and branches" do
    zayed = Branch.create!(provider: @academy, name: "Zayed", status: "active")
    coach = add(branch_ids: [ @main.id ])

    Service.update!(@academy, coach, name: "Sarah", sports: %w[yoga], branch_ids: [ zayed.id ])

    coach.reload
    assert_equal [ "Sarah", %w[yoga], [ zayed.id ] ], [ coach.name, coach.sports, coach.coach_branches.pluck(:branch_id) ]
  end

  test "update refuses un-assigning a branch where the coach has a published rule" do
    zayed = Branch.create!(provider: @academy, name: "Zayed", status: "active")
    coach = add(branch_ids: [ @main.id ])
    AvailabilityRule.create!(provider: @academy, branch: @main, coach: coach, kind: "group", weekday: 1,
                             start_time: "10:00", end_time: "11:00", capacity: 5, published: true)

    assert_api_error(409, "coach has slots at this branch") { Service.update!(@academy, coach, branch_ids: [ zayed.id ]) }
  end

  test "update with nothing given is a 400" do
    assert_api_error(400) { Service.update!(@academy, add) }
  end

  test "coaches flag can be switched on the owner but not on a coach" do
    Service.update!(@academy, @owner, coaches: false)
    assert_equal false, @owner.reload.coaches

    assert_api_error(400) { Service.update!(@academy, add, coaches: false) }
  end

  test "remove stops future sessions but keeps booked ones" do
    coach = add
    token = ProviderApp::RefreshTokens.issue(coach.id)
    rule = AvailabilityRule.create!(provider: @academy, branch: @main, coach_id: coach.id, kind: "private",
                                    weekday: 1, start_time: "09:00", end_time: "10:00", published: true)
    open_slot = SessionSlot.create!(provider: @academy, branch: @main, coach_id: coach.id, rule_id: rule.id, kind: "private",
                                    starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 1)
    booked = SessionSlot.create!(provider: @academy, branch: @main, coach_id: coach.id, kind: "private",
                                 starts_at: 4.days.from_now, ends_at: 4.days.from_now + 1.hour, capacity: 1, booked_count: 1)

    assert_nil Service.remove!(@academy, coach)

    coach.reload
    assert_equal [ "removed", [] ], [ coach.status, coach.sports ]
    assert_nil ProviderApp::RefreshTokens.rotate(token)
    assert_equal false, rule.reload.published
    assert_not SessionSlot.exists?(open_slot.id)
    assert SessionSlot.exists?(booked.id)
  end

  test "the owner cannot be removed" do
    assert_api_error(409, "cannot remove the owner") { Service.remove!(@academy, @owner) }
  end

  def with_stub(target, name, impl)
    original = target.method(name)
    target.define_singleton_method(name) { |*args, **opts| impl.call(*args, **opts) }
    yield
  ensure
    target.define_singleton_method(name, original)
  end

  def capture_sms
    texts = []
    with_stub(CoachApp::OtpSender, :deliver_text, ->(phone, body) { texts << [ phone, body ] }) { yield }
    texts
  end

  test "add sends the invite SMS naming the academy, in Arabic and English" do
    coach = nil
    texts = capture_sms { coach = add }

    assert_equal 1, texts.size
    phone, body = texts.first
    assert_equal "+201011112222", phone
    assert_includes body, "Acad"
    assert_match(/Activate my account/, body)
    assert_match(/تفعيل حسابي/, body)
    assert_equal true, coach.invite_sms_sent
  end

  test "re-adding a removed coach sends the invite again" do
    coach = add
    Service.remove!(@academy, coach)
    texts = capture_sms { add }

    assert_equal 1, texts.size
  end

  test "re-adding an invited coach of the same academy updates them and sends the SMS again" do
    first = add
    coach = nil
    texts = capture_sms { coach = add(sports: %w[tennis]) }

    assert_equal first.id, coach.id
    assert_equal %w[tennis], coach.sports
    assert_equal 1, texts.size
    assert_equal true, coach.invite_sms_sent
  end

  test "re-adding an active coach is refused and sends nothing" do
    coach = add
    coach.update!(status: "active")
    texts = capture_sms { assert_api_error(409, "phone already registered") { add } }

    assert_empty texts
  end

  test "an invited coach of another provider still gives 409" do
    other = Provider.create!(name: "Other", kind: "academy", status: "approved", sports: [])
    Branch.create!(provider: other, name: "B", status: "active")
    Service.add!(other, name: "X", phone: "+201011112222", sports: %w[swimming])
    texts = capture_sms { assert_api_error(409) { add } }

    assert_empty texts
  end

  test "no SMS when the transaction rolls back" do
    texts = capture_sms do
      with_stub(ProviderApp::CoachBranches, :assign!, ->(*, **) { raise "boom" }) { assert_raises(RuntimeError) { add } }
    end

    assert_empty texts
  end

  test "a failed SMS does not undo the add" do
    with_stub(CoachApp::OtpSender, :deliver_text, ->(*) { raise ApiError.new(502, "could not send code") }) do
      coach = add
      assert_equal false, coach.invite_sms_sent
      assert coach.persisted?
    end
  end
end
