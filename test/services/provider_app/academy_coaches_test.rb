require "test_helper"
require "support/documents_mark"

class ProviderApp::AcademyCoachesTest < ActiveSupport::TestCase
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze
  Service = ProviderApp::AcademyCoaches

  include DocumentsMark

  setup do
    @academy = give_sports(Provider.create!(name: "Acad", kind: "academy", status: "approved"), :swimming, :tennis, :football, :yoga)
    @main = Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201088770001",
                             password_hash: HASH, is_owner: true, status: "active")
  end

  def add(phone: "+201011112222", sports: %w[swimming], **opts)
    Service.add!(@academy, name: " Sara ", phone: phone, sports: sports, **{ details: { gender: "female" } }.merge(opts))
  end

  def assert_api_error(status, message = nil)
    error = assert_raises(ApiError) { yield }
    assert_equal status, error.status
    assert_equal message, error.message if message
  end

  test "add creates an invited coach with sports and the only branch assigned" do
    coach = add

    assert_equal [ "Sara", "+201011112222", "invited", %w[swimming], true, false ],
                 [ coach.name, coach.phone, coach.status, coach.sport_keys, coach.coaches, coach.is_owner ]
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

    coach.update_columns(email: "previous-holder@example.com")
    again = add

    assert_nil again.reload.email
    assert_equal coach.id, again.id
    assert_equal "invited", again.status
    assert_nil again.reload.password_hash
  end

  def held_package!(sport)
    package = ProviderPackage.create!(provider: @academy, name: "#{sport} pack", duration_days: 30, price_piastres: 80_000,
                                      session_count: 8, booking_type: "group", sport_id: sport && sport_id(sport))
    client = Client.create!(phone: "+201066699001", password_hash: HASH, full_name: "Holder")
    Subscription.create!(client: client, coach: nil, partner_type: "training", provider_id: @academy.id, provider_package_id: package.id,
                         status: "active", price_piastres: 80_000, commission_percent: 10, commission_piastres: 8_000, sport_id: sport && sport_id(sport),
                         starts_at: 1.day.ago, ends_at: 30.days.from_now, sessions_total: 8, sessions_used: 0)
  end

  test "adding a coach needs a sport" do
    assert_api_error(400, "validation failed") { add(sports: []) }
    assert_equal 0, @academy.gym_users.where(is_owner: false).count
  end

  test "editing a coach keeps them with a sport, even one saved before without" do
    coach = add
    assert_api_error(400, "validation failed") { Service.update!(@academy, coach, sports: []) }

    give_sports(coach)
    assert_api_error(400, "validation failed") { Service.update!(@academy, coach, name: "Sarah") }
    Service.update!(@academy, coach, name: "Sarah", sports: %w[tennis])
    assert_equal [ "Sarah", %w[tennis] ], [ coach.reload.name, coach.sport_keys ]
  end

  test "the owner who starts coaching in a one-branch academy gets that branch" do
    @owner.update!(coaches: false)
    give_sports(@owner, "football")
    Service.update!(@academy, @owner, coaches: true)
    assert_equal [ @main.id ], @owner.reload.coach_branches.pluck(:branch_id)
  end

  test "with two branches, starting to coach assigns nothing by itself" do
    Branch.create!(provider: @academy, name: "Zayed", status: "active")
    @owner.update!(coaches: false)
    give_sports(@owner, "football")
    Service.update!(@academy, @owner, coaches: true)
    assert_equal [], @owner.reload.coach_branches.pluck(:branch_id)
  end

  test "the owner starts coaching only with a sport" do
    @owner.update!(coaches: false)
    give_sports(@owner)

    assert_api_error(400, "validation failed") { Service.update!(@academy, @owner, coaches: true) }
    assert_equal false, @owner.reload.coaches

    Service.update!(@academy, @owner, coaches: true, sports: %w[football])
    assert_equal [ true, %w[football] ], [ @owner.reload.coaches, @owner.sport_keys ]
  end

  test "the owner can't start coaching again with a kept sport the academy dropped" do
    @owner.update!(coaches: false)
    give_sports(@owner, "football")
    @academy.sport_ids = Sport.where(key: %w[swimming tennis yoga]).ids

    assert_api_error(400, "sport not in academy") { Service.update!(@academy, @owner, coaches: true) }
    assert_equal false, @owner.reload.coaches

    Service.update!(@academy, @owner, coaches: true, sports: %w[tennis])
    assert_equal [ true, %w[tennis] ], [ @owner.reload.coaches, @owner.sport_keys ]
  end

  test "the owner can't stop coaching while clients hold a sport only they teach" do
    @owner.update!(coaches: true)
    give_sports(@owner, "football")
    held_package!("football")

    assert_api_error(409, "sport in use") { Service.update!(@academy, @owner, coaches: false) }
    assert_equal true, @owner.reload.coaches
  end

  test "removing the only coach of a sport clients hold is refused" do
    @owner.update!(coaches: false)
    coach = add(sports: %w[tennis])
    held_package!("tennis")

    assert_api_error(409, "sport in use") { Service.remove!(@academy, coach) }
    assert_equal "invited", coach.reload.status
  end

  test "update changes name, sports and branches" do
    zayed = Branch.create!(provider: @academy, name: "Zayed", status: "active")
    coach = add(branch_ids: [ @main.id ])

    Service.update!(@academy, coach, name: "Sarah", sports: %w[yoga], branch_ids: [ zayed.id ])

    coach.reload
    assert_equal [ "Sarah", %w[yoga], [ zayed.id ] ], [ coach.name, coach.sport_keys, coach.coach_branches.pluck(:branch_id) ]
  end

  test "update refuses un-assigning a branch where the coach has a published rule" do
    zayed = Branch.create!(provider: @academy, name: "Zayed", status: "active")
    coach = add(branch_ids: [ @main.id ])
    AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @main, coach: coach, kind: "group", weekday: 1,
                             start_time: "10:00", end_time: "11:00", capacity: 5, published: true)

    assert_api_error(409, "coach has slots at this branch") { Service.update!(@academy, coach, branch_ids: [ zayed.id ]) }
  end

  test "update with nothing given is a 400" do
    assert_api_error(400) { Service.update!(@academy, add) }
  end

  test "coaches flag can be switched on the owner but not on a coach" do
    give_sports(@owner, "swimming")
    Service.update!(@academy, @owner, coaches: false)
    assert_equal false, @owner.reload.coaches

    assert_api_error(400) { Service.update!(@academy, add, coaches: false) }
  end

  test "remove stops future sessions but keeps booked ones" do
    coach = add
    token = ProviderApp::RefreshTokens.issue(coach.id)
    rule = AvailabilityRule.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @main, coach_id: coach.id, kind: "private",
                                    weekday: 1, start_time: "09:00", end_time: "10:00", published: true)
    open_slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @main, coach_id: coach.id, rule_id: rule.id, kind: "private",
                                    starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour, capacity: 1)
    booked = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @main, coach_id: coach.id, kind: "private",
                                 starts_at: 4.days.from_now, ends_at: 4.days.from_now + 1.hour, capacity: 1, booked_count: 1)

    assert_nil Service.remove!(@academy, coach)

    coach.reload
    assert_equal [ "removed", [] ], [ coach.status, coach.sport_keys ]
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

  # The invites queued meanwhile (notify invite.coach, Task 19), as [phone, kind, place name].
  def capture_sms
    before = OutboxMessage.where(kind: "notify").pluck(:id)
    yield
    OutboxMessage.where(kind: "notify").where.not(id: before).order(:created_at).map(&:payload)
                 .select { _1["type"] == "invite.coach" }
                 .map { |p| GymUser.find(p.dig("to", "id")).then { [ _1.phone, :coach_invite, _1.provider.name ] } }
  end

  test "add sends the coach invite naming the academy" do
    coach = nil
    texts = capture_sms { coach = add }

    assert_equal [ [ "+201011112222", :coach_invite, @academy.name ] ], texts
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
    assert_equal %w[tennis], coach.sport_keys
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
    other = give_sports(Provider.create!(name: "Other", kind: "academy", status: "approved"), :swimming)
    Branch.create!(provider: other, name: "B", status: "active")
    Service.add!(other, name: "X", phone: "+201011112222", sports: %w[swimming], details: { gender: "female" })
    texts = capture_sms { assert_api_error(409) { add } }

    assert_empty texts
  end

  test "no SMS when the transaction rolls back" do
    texts = capture_sms do
      with_stub(ProviderApp::CoachBranches, :assign!, ->(*, **) { raise "boom" }) { assert_raises(RuntimeError) { add } }
    end

    assert_empty texts
  end

  test "the invite is queued in the add's transaction with exactly the contract's keys" do
    coach = add
    row = OutboxMessage.where(kind: "notify").sole

    assert_equal({ "v" => 1, "type" => "invite.coach", "channels" => [ "whatsapp" ], "to" => { "type" => "provider", "id" => coach.id },
                   "refs" => { "gymUserId" => coach.id }, "facts" => {} }, row.payload)
    assert_equal true, coach.invite_sms_sent
  end

  # A3 Task 3, paths 5-7: adding, editing and starting over refresh the academy's saved mark.
  test "removed holder added again starts over and closes sport" do
    sara = add
    swim_set!(sara)
    refresh_mark!(@academy.id)
    assert swim_mark(@academy)
    sara.update_columns(status: "removed")
    refresh_mark!(@academy.id)
    ProviderSport.where(provider_id: @academy.id).update_all(documents_approved: true) # stale on purpose: the add puts it right
    add
    assert_empty SportDocumentFile.where(gym_user_id: sara.id)
    assert_equal "waiting", sara.reload.approval_status
    assert_not swim_mark(@academy)
  end

  test "holder stops teaching sport closes it" do
    sara = add
    swim_set!(sara)
    refresh_mark!(@academy.id)
    assert swim_mark(@academy)
    Service.update!(@academy, sara, sports: %w[tennis])
    assert_not swim_mark(@academy)
    Service.update!(@academy, sara, sports: %w[tennis swimming])
    assert swim_mark(@academy), "teaching it again with the approved files kept"
  end

  test "owner stops coaching closes owners set when shown" do
    @owner.update!(coaches: true)
    give_sports(@owner, :swimming) # approved: the owner gets the approved cards (test_helper)
    refresh_mark!(@academy.id)
    assert swim_mark(@academy)
    Service.update!(@academy, @owner, coaches: false)
    assert_not swim_mark(@academy)
    assert_equal academy_set_approved_a(@academy.id, sport_id("swimming")), swim_mark(@academy)
  end
end
