require "test_helper"
require "support/trips"

# One-off sessions: tells the right clients, or books a private session straight in for one client.
class ProviderApp::SessionCreateTest < ActiveSupport::TestCase
  include Trips
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @provider = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @branch = Branch.create!(provider: @provider, name: "Zayed", status: "active")
    @owner = GymUser.create!(provider: @provider, name: "Omar Hassan", phone: "+201012370099", password_hash: HASH,
                             is_owner: true, coaches: true, status: "active")
    @owner.coach_branches.create!(branch_id: @branch.id)
    give_sports(@owner, "swimming")
    @seq = 0
    @start = 3.days.from_now.change(hour: 14, min: 0)
  end

  def client(gender: nil)
    @seq += 1
    c = Client.create!(phone: format("+2010777%05d", @seq), password_hash: HASH, full_name: "Client #{@seq}", email: "c#{@seq}@example.com")
    ClientHealthProfile.create!(client_id: c.id, gender: gender) if gender
    c
  end

  def package(kind)
    ProviderPackage.create!(sport_id: sport_id("swimming"), provider: @provider, name: "#{kind} pack", duration_days: 30, price_piastres: 80_000,
                            session_count: 8, booking_type: kind)
  end

  def sub(client, pkg, used: 0, total: 8, ends_at: 30.days.from_now)
    Subscription.create!(client: client, coach: nil, partner_type: "training", provider_id: @provider.id, provider_package_id: pkg.id, sport_id: pkg.sport_id,
                         status: "active", price_piastres: 80_000, commission_percent: 10, commission_piastres: 8_000,
                         starts_at: 10.days.ago, ends_at: ends_at, sessions_total: total, sessions_used: used)
  end

  # The owner's own sessions carry the owner's id at an academy (A4).
  def attrs(**o)
    { branch_id: @branch.id, coach_id: @owner.id, kind: "group", starts_at: @start, ends_at: @start + 1.hour, capacity: 6, audience: "mixed", sport_id: sport_id("swimming") }.merge(o)
  end

  def create(client_id: nil, **o) = ProviderApp::SessionCreate.call(provider: @provider, attrs: attrs(**o), created_by: @owner, client_id: client_id)
  # The notify requests written (Node words them: src/notify/catalog/session-staff.ts, whose tests hold the old text).
  def notices(type = nil) = OutboxMessage.where(kind: "notify").order(:created_at).map(&:payload).select { type.nil? || _1["type"] == type }
  def iso(time) = time.utc.iso8601(3)

  test "open group session creates the slot and asks Notify to tell each told client, in one insert" do
    a = client
    b = client
    client # no package: not told
    sub(a, package("group"))
    sub(b, package("group"))
    OutboxMessage.delete_all
    result = create
    assert_equal 2, result[:notified]
    assert_nil result[:booked_client_id]
    assert_equal "open", result[:slot].status
    assert_equal 2, notices.size
    assert_equal [ a.id, b.id ].sort, notices.map { _1.dig("to", "id") }.sort
    assert_equal({ "v" => 1, "type" => "session.new.client", "channels" => %w[in_app push], "to" => { "type" => "client", "id" => notices.first.dig("to", "id") },
                   "refs" => { "slotId" => result[:slot].id }, "facts" => { "startsAt" => iso(result[:slot].starts_at), "capacity" => 6 } }, notices.first)
    assert_equal 0, Notification.count # Node writes the in-app rows now
  end

  test "at a hidden branch the session is added and nobody is told; a client booked into it is" do
    c = client
    sub(c, package("group"))
    sub(c, package("private"))
    @branch.update!(status: "hidden")
    OutboxMessage.delete_all
    result = create
    assert_equal "open", result[:slot].status
    assert_equal 0, result[:notified]
    assert_empty notices

    booked = create(client_id: c.id, kind: "private", capacity: 1, starts_at: @start + 2.hours, ends_at: @start + 3.hours)
    assert_equal [ c.id ], notices.map { _1.dig("to", "id") }
    assert_equal c.id, booked[:booked_client_id]
  end

  test "a client who already has a session then, at any provider, can't be booked" do
    c = client
    sub(c, package("private"))
    other = Provider.create!(name: "Padel House", kind: "trainer", status: "approved")
    place = Branch.create!(provider: other, name: "Main", status: "active")
    taken = SessionSlot.create!(sport_id: sport_id("swimming"), provider: other, branch: place, kind: "group", capacity: 5, booked_count: 1, starts_at: @start + 30.minutes, ends_at: @start + 90.minutes, status: "open")
    booking = Booking.create!(client: c, slot: taken, provider: other, subscription_id: SecureRandom.uuid, party_size: 1, status: "booked")
    ask = -> { create(client_id: c.id, kind: "private", capacity: 1) }

    assert_no_difference -> { SessionSlot.count } do
      assert_equal "client busy", assert_raises(ApiError, &ask).message
      booking.update!(status: "pending_payment")
      assert_equal "client busy", assert_raises(ApiError, &ask).message
    end
    taken.update!(starts_at: @start + 1.hour, ends_at: @start + 2.hours) # touching is fine
    assert_equal c.id, ask.call[:booked_client_id]
  end

  test "booked for a client inserts a booked booking, increments counts, and tells only that client with the left count" do
    c = client
    other = client
    pkg = package("private")
    s = sub(c, pkg, used: 2)
    sub(other, pkg)
    OutboxMessage.delete_all
    result = create(client_id: c.id, kind: "private", capacity: 1)
    assert_equal 1, result[:notified]
    assert_equal c.id, result[:booked_client_id]
    slot = result[:slot].reload
    assert_equal 1, slot.booked_count
    b = Booking.find_by!(slot_id: slot.id)
    assert_equal [ c.id, "booked", 1, s.id ], [ b.client_id, b.status, b.party_size, b.subscription_id ]
    assert_equal 3, s.reload.sessions_used
    assert_equal 1, notices.size
    p = notices.first
    assert_equal [ "session.booked_by_staff.client", %w[in_app push], { "type" => "client", "id" => c.id } ], p.values_at("type", "channels", "to")
    assert_equal({ "bookingId" => b.id }, p["refs"])
    assert_equal({ "startsAt" => iso(slot.starts_at), "left" => 5 }, p["facts"])
  end

  test "booking uses the earliest-ending eligible private package" do
    c = client
    pkg = package("private")
    late = sub(c, pkg, ends_at: 40.days.from_now)
    early = sub(c, pkg, ends_at: 10.days.from_now)
    result = create(client_id: c.id, kind: "private", capacity: 1)
    assert_equal early.id, Booking.find_by!(slot_id: result[:slot].id).subscription_id
    assert_equal 1, early.reload.sessions_used
    assert_equal 0, late.reload.sessions_used
    assert_equal 15, notices.last.dig("facts", "left")
  end

  test "client with no sessions left gives 409 and leaves no slot and no outbox rows" do
    c = client
    sub(c, package("private"), used: 8)
    OutboxMessage.delete_all
    before = SessionSlot.count
    e = assert_raises(ApiError) { create(client_id: c.id, kind: "private", capacity: 1) }
    assert_equal [ 409, "client cannot be booked" ], [ e.status, e.message ]
    assert_equal before, SessionSlot.count
    assert_equal 0, OutboxMessage.count
    assert_equal 0, Booking.count
  end

  test "client failing the audience check gives 409" do
    c = client(gender: "male")
    sub(c, package("private"))
    e = assert_raises(ApiError) { create(client_id: c.id, kind: "private", capacity: 1, audience: "women") }
    assert_equal 409, e.status
    assert_equal 0, SessionSlot.where(provider_id: @provider.id).count
    assert_equal 0, OutboxMessage.count
  end

  test "client_id on a group session gives 422" do
    c = client
    e = assert_raises(ApiError) { create(client_id: c.id) }
    assert_equal [ 422, "client only for private sessions" ], [ e.status, e.message ]
  end

  test "overlapping open slot of the same coach gives 409 coach busy with the conflict" do
    create
    e = assert_raises(ApiError) { create(starts_at: @start + 30.minutes, ends_at: @start + 90.minutes) }
    assert_equal [ 409, "coach busy" ], [ e.status, e.message ]
    assert_equal "Zayed", e.extra[:conflict][:branchName]
    assert_equal @start.iso8601, e.extra[:conflict][:startsAt]
    assert_equal 1, SessionSlot.where(provider_id: @provider.id).count
    create(starts_at: @start + 1.hour, ends_at: @start + 2.hours) # touching ends are fine
  end

  test "start in the past or under an hour away gives 400 session too soon" do
    [ 1.hour.ago, 30.minutes.from_now ].each do |t|
      e = assert_raises(ApiError) { create(starts_at: t, ends_at: t + 1.hour) }
      assert_equal [ 400, "session too soon" ], [ e.status, e.message ]
    end
    assert_equal 0, SessionSlot.where(provider_id: @provider.id).count
  end

  test "start more than 30 days ahead gives 400 session too far" do
    t = 31.days.from_now
    e = assert_raises(ApiError) { create(starts_at: t, ends_at: t + 1.hour) }
    assert_equal [ 400, "session too far" ], [ e.status, e.message ]
    t = 29.days.from_now
    create(starts_at: t, ends_at: t + 1.hour)
  end

  def coach_user
    u = GymUser.create!(provider: @provider, name: "Sara Coach", phone: "+201012370088", password_hash: HASH,
                        is_owner: false, coaches: true, status: "active")
    u.coach_branches.create!(branch_id: @branch.id)
    give_sports(u, "swimming")
  end

  def coach_pushes(user) = notices("session.added.staff").select { _1.dig("to", "id") == user.id }

  test "owner adding a session for an academy coach tells that coach (session.added.staff)" do
    sara = coach_user
    OutboxMessage.delete_all
    slot = ProviderApp::SessionCreate.call(provider: @provider, attrs: attrs(coach_id: sara.id), created_by: @owner)[:slot]
    msgs = coach_pushes(sara)
    assert_equal 1, msgs.size
    assert_equal [ %w[in_app push], { "type" => "provider", "id" => sara.id }, { "slotId" => slot.id } ], msgs.first.values_at("channels", "to", "refs")
    assert_equal({ "startsAt" => iso(slot.starts_at), "coachId" => sara.id }, msgs.first["facts"])
  end

  test "admin adding a session for the owner (the owner's id) pushes the owner" do
    admin = AdminUser.first || AdminUser.create!(email: "a@example.com", password: "secret12345", name: "Admin")
    OutboxMessage.delete_all
    ProviderApp::SessionCreate.call(provider: @provider, attrs: attrs(coach_id: @owner.id), created_by: admin)
    assert_equal 1, coach_pushes(@owner).size
  end

  def gym_setup
    gym = Provider.create!(name: "Iron Gym", kind: "gym", status: "approved")
    branch = Branch.create!(provider: gym, name: "Maadi", status: "active")
    owner = GymUser.create!(provider: gym, name: "Gym Owner", phone: "+201012370077", password_hash: HASH,
                            is_owner: true, coaches: false, status: "active")
    [ gym, branch, owner ]
  end

  test "gym keeps main's rule: 10 minutes or 40 days ahead is fine, the past is not, and no coach push" do
    gym, branch, owner = gym_setup
    admin = AdminUser.first || AdminUser.create!(email: "g@example.com", password: "Secret12345", name: "Admin")
    OutboxMessage.delete_all
    [ 10.minutes.from_now, 40.days.from_now ].each do |t|
      a = { branch_id: branch.id, coach_id: nil, kind: "group", starts_at: t, ends_at: t + 1.hour, capacity: 6, audience: "mixed" }
      ProviderApp::SessionCreate.call(provider: gym, attrs: a, created_by: admin)
    end
    assert_empty notices.select { _1.dig("to", "id") == owner.id }
    e = assert_raises(ApiError) do
      ProviderApp::SessionCreate.call(provider: gym, created_by: admin,
        attrs: { branch_id: branch.id, coach_id: nil, kind: "group", starts_at: 1.minute.ago, ends_at: 1.hour.from_now, capacity: 6, audience: "mixed" })
    end
    assert_equal [ 400, "session must start in the future" ], [ e.status, e.message ]
  end

  test "a failed client booking leaves no coach push" do
    sara = coach_user
    OutboxMessage.delete_all
    e = assert_raises(ApiError) do
      ProviderApp::SessionCreate.call(provider: @provider, attrs: attrs(coach_id: sara.id, kind: "private", capacity: 1),
                                      created_by: @owner, client_id: client.id)
    end
    assert_equal 409, e.status
    assert_empty coach_pushes(sara)
    assert_equal 0, SessionSlot.where(provider_id: @provider.id).count
  end

  test "no coach push when the coach created it or the owner created their own" do
    sara = coach_user
    OutboxMessage.delete_all
    ProviderApp::SessionCreate.call(provider: @provider, attrs: attrs(coach_id: sara.id), created_by: sara)
    ProviderApp::SessionCreate.call(provider: @provider, attrs: attrs(coach_id: @owner.id, starts_at: @start + 5.hours, ends_at: @start + 6.hours), created_by: @owner)
    assert_empty coach_pushes(sara)
    assert_empty coach_pushes(@owner)
  end

  # The words (copy, places grammar, digits in names) are Node's now: src/notify/catalog/session-staff.test.ts holds Rails' old text,
  # and test/notify/session_staff_compare_test.rb proves old and new send the same. Here: the facts they are worded from.
  test "a group session's places are a fact; a private session has none" do
    sub(client, package("group"))
    sub(client, package("private"))
    OutboxMessage.delete_all
    group = create(capacity: 12)[:slot]
    priv = create(kind: "private", capacity: 1, starts_at: @start + 1.day, ends_at: @start + 1.day + 1.hour)[:slot]
    assert_equal({ "startsAt" => iso(group.starts_at), "capacity" => 12 }, notices.find { _1.dig("refs", "slotId") == group.id }["facts"])
    assert_equal({ "startsAt" => iso(priv.starts_at) }, notices.find { _1.dig("refs", "slotId") == priv.id }["facts"])
  end

  def advisory_locks = SessionSlot.connection.select_values("SELECT objid FROM pg_locks WHERE locktype = 'advisory' AND pid = pg_backend_pid()")

  test "create takes a per-coach lock, the same one each time for the owner" do
    assert_empty advisory_locks
    create
    assert_equal 1, advisory_locks.uniq.size
    create(starts_at: @start + 2.hours, ends_at: @start + 3.hours, coach_id: @owner.id)
    assert_equal 1, advisory_locks.uniq.size
    sara = give_sports(GymUser.create!(provider: @provider, name: "Sara", phone: "+201012370001", password_hash: HASH, coaches: true, status: "active"), "swimming")
    sara.coach_branches.create!(branch_id: @branch.id)
    create(starts_at: @start + 4.hours, ends_at: @start + 5.hours, coach_id: sara.id)
    assert_equal 2, advisory_locks.uniq.size
  end

  test "a second create at the same time sees the first and is refused without booking the client" do
    c = client
    s = sub(c, package("private"))
    create(kind: "private", capacity: 1)
    OutboxMessage.delete_all
    e = assert_raises(ApiError) { create(client_id: c.id, kind: "private", capacity: 1) }
    assert_equal 409, e.status
    assert_equal 0, s.reload.sessions_used
    assert_equal 0, OutboxMessage.count
  end

  test "an unassigned coach is refused and no slot is made" do
    sara = give_sports(GymUser.create!(provider: @provider, name: "Sara", phone: "+201012370001", password_hash: HASH, coaches: true, status: "active"), "swimming")
    e = assert_raises(ApiError) { create(coach_id: sara.id) }
    assert_equal [ 409, "coach not at this branch" ], [ e.status, e.message ]
    assert_equal 0, SessionSlot.where(provider_id: @provider.id).count
    sara.coach_branches.create!(branch_id: @branch.id)
    assert create(coach_id: sara.id)[:slot].persisted?
  end

  test "open-session pushes go out only for an approved provider" do
    sub(client, package("group"))
    @provider.update!(status: "incomplete")
    OutboxMessage.delete_all
    result = create
    assert result[:slot].persisted?
    assert_equal 0, result[:notified]
    assert_equal 0, OutboxMessage.count
  end

  test "an incomplete provider can still book a client in" do
    c = client
    sub(c, package("private"))
    @provider.update!(status: "incomplete")
    result = create(kind: "private", capacity: 1, client_id: c.id)
    assert_equal c.id, result[:booked_client_id]
  end

  test "overlap check does not apply to gyms" do
    gym = Provider.create!(name: "Iron Gym", kind: "gym", status: "approved")
    gb = Branch.create!(provider: gym, name: "Main", status: "active")
    GymUser.create!(provider: gym, name: "Gym Owner", phone: "+201012370055", password_hash: HASH, is_owner: true, status: "active")
    2.times do
      ProviderApp::SessionCreate.call(provider: gym, created_by: @owner,
        attrs: { branch_id: gb.id, coach_id: nil, kind: "group", starts_at: @start, ends_at: @start + 1.hour, capacity: 6, audience: "mixed" })
    end
    assert_equal 2, SessionSlot.where(provider_id: gym.id).count
  end

  test "a package pays only for a session that starts before it ends" do
    c = client
    short = sub(c, package("private"), ends_at: @start)
    error = assert_raises(ApiError) { create(client_id: c.id, kind: "private", capacity: 1) }
    assert_equal [ 409, "client cannot be booked" ], [ error.status, error.message ]
    assert_equal 0, short.reload.sessions_used

    long = sub(c, package("private"), ends_at: @start + 1.minute)
    longest = sub(c, package("private"), ends_at: @start + 9.days)
    create(client_id: c.id, kind: "private", capacity: 1)
    assert_equal [ 0, 1, 0 ], [ short, long, longest ].map { _1.reload.sessions_used }
  end

  # R24: one Notify.many! for every client told, so telling 100 costs the same statements as telling 1.
  test "telling 1 client or 100 sends the same number of statements" do
    pkg = package("group")
    counts = [ 1, 100 ].each_with_index.map do |n, i|
      SessionSlot.where(provider_id: @provider.id).delete_all
      Subscription.where(provider_id: @provider.id).delete_all
      n.times { sub(client, pkg) }
      OutboxMessage.delete_all
      result = nil
      sent = trips { result = create(starts_at: @start + i.days, ends_at: @start + i.days + 1.hour) }
      assert_equal n, result[:notified]
      assert_equal n, notices("session.new.client").size
      sent.size
    end
    assert_equal counts.first, counts.last, "statements for 1 client vs 100: #{counts.inspect}"
    assert_operator counts.first, :<=, 20, "statements for one create (20 measured 2026-12-22)"
  end

  test "a client whose package ends before the session is not told about it" do
    sub(client, package("group"), ends_at: 1.day.from_now)
    sub(client, package("group"))
    assert_equal 1, create[:notified]
  end
  test "A4 review: a client booked into an academy session with no coach asks the owner to choose one, at the stage it is in" do
    c = client
    sub(c, package("private"))
    OutboxMessage.delete_all
    at = Time.current.change(usec: 0) + 3.hours
    result = create(client_id: c.id, kind: "private", capacity: 1, coach_id: nil, starts_at: at, ends_at: at + 1.hour)
    asked = notices("session.needs_coach")
    assert_equal [ [ @owner.id, result[:slot].id, iso(at) ] ], asked.map { [ _1.dig("to", "id"), _1.dig("refs", "slotId"), _1.dig("facts", "startsAt") ] }
    assert_equal 2, result[:slot].reload.needs_coach_reminded # 3 hours ahead: the 6-hour reminder is already "sent"
  end

  test "A4 review: a session with a coach asks nobody to choose one" do
    c = client
    sub(c, package("private"))
    OutboxMessage.delete_all
    result = create(client_id: c.id, kind: "private", capacity: 1)
    assert_empty notices("session.needs_coach")
    assert_equal 0, result[:slot].reload.needs_coach_reminded
  end

  test "C Task 5: booking straight into a full session is refused (409), nothing taken" do
    c = client
    s = sub(c, package("private"))
    full = SessionSlot.create!(provider: @provider, branch: @branch, coach_id: @owner.id, kind: "private", starts_at: @start, ends_at: @start + 1.hour,
                               capacity: 1, booked_count: 1, status: "open", audience: "mixed", sport_id: sport_id("swimming"))
    error = assert_raises(ApiError) { ProviderApp::SessionCreate.send(:book!, @provider, full, c.id, Time.current) }
    assert_equal [ 409, "session full" ], [ error.status, error.message ]
    assert_equal [ 1, 0 ], [ full.reload.booked_count, s.reload.sessions_used ]
  end

end
