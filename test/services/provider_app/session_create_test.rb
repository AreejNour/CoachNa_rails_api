require "test_helper"

# One-off sessions: tells the right clients, or books a private session straight in for one client.
class ProviderApp::SessionCreateTest < ActiveSupport::TestCase
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    @provider = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @branch = Branch.create!(provider: @provider, name: "Zayed", status: "active")
    @owner = GymUser.create!(provider: @provider, name: "Omar Hassan", phone: "+201012370099", password_hash: HASH,
                             is_owner: true, coaches: true, status: "active")
    @owner.coach_branches.create!(branch_id: @branch.id)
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
    ProviderPackage.create!(provider: @provider, name: "#{kind} pack", duration_days: 30, price_piastres: 80_000,
                            session_count: 8, booking_type: kind)
  end

  def sub(client, pkg, used: 0, total: 8, ends_at: 30.days.from_now)
    Subscription.create!(client: client, coach: nil, partner_type: "training", provider_id: @provider.id, provider_package_id: pkg.id,
                         status: "active", price_piastres: 80_000, commission_percent: 10, commission_piastres: 8_000,
                         starts_at: 10.days.ago, ends_at: ends_at, sessions_total: total, sessions_used: used)
  end

  def attrs(**o)
    { branch_id: @branch.id, coach_id: nil, kind: "group", starts_at: @start, ends_at: @start + 1.hour, capacity: 6, audience: "mixed" }.merge(o)
  end

  def create(client_id: nil, **o) = ProviderApp::SessionCreate.call(provider: @provider, attrs: attrs(**o), created_by: @owner, client_id: client_id)
  def pushes = OutboxMessage.where(kind: "push").order(:created_at).map(&:payload)

  test "open group session creates the slot and pushes one notification per told client with screen training_slot" do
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
    assert_equal 2, pushes.size
    assert_equal [ a.id, b.id ].sort, pushes.map { _1.dig("recipient", "id") }.sort
    data = pushes.first["data"]
    assert_equal({ "screen" => "training_slot", "providerId" => @provider.id, "branchId" => @branch.id, "slotId" => result[:slot].id }, data)
    assert_equal 2, Notification.where(type: "training_session_new").count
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
    assert_empty pushes

    booked = create(client_id: c.id, kind: "private", capacity: 1, starts_at: @start + 2.hours, ends_at: @start + 3.hours)
    assert_equal [ c.id ], pushes.map { _1.dig("recipient", "id") }
    assert_equal c.id, booked[:booked_client_id]
  end

  test "a client who already has a session then, at any provider, can't be booked" do
    c = client
    sub(c, package("private"))
    other = Provider.create!(name: "Padel House", kind: "trainer", status: "approved")
    place = Branch.create!(provider: other, name: "Main", status: "active")
    taken = SessionSlot.create!(provider: other, branch: place, kind: "group", capacity: 5, booked_count: 1, starts_at: @start + 30.minutes, ends_at: @start + 90.minutes, status: "open")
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

  test "booked for a client inserts a booked booking, increments counts, and pushes only that client with the left count" do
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
    assert_equal 1, pushes.size
    p = pushes.first
    assert_equal c.id, p.dig("recipient", "id")
    assert_equal({ "screen" => "training_bookings", "slotId" => slot.id }, p["data"])
    assert_equal "training_session_booked", Notification.last.type
    assert_match "5 left", p.dig("body", "en")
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
    assert_match "15 left", pushes.last.dig("body", "en")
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
    u
  end

  def coach_pushes(user) = pushes.select { _1.dig("recipient", "id") == user.id }

  test "owner adding a session for an academy coach pushes session_added to that coach" do
    sara = coach_user
    OutboxMessage.delete_all
    ProviderApp::SessionCreate.call(provider: @provider, attrs: attrs(coach_id: sara.id), created_by: @owner)
    msgs = coach_pushes(sara)
    assert_equal 1, msgs.size
    assert_equal({ "ar" => "تمت إضافة حصة جديدة لك", "en" => "New session added for you" }, msgs.first["title"])
    assert_includes msgs.first["body"]["en"], "Zayed"
  end

  test "admin adding a session for the owner (no coach) pushes the owner" do
    admin = AdminUser.first || AdminUser.create!(email: "a@example.com", password: "secret12345", name: "Admin")
    OutboxMessage.delete_all
    ProviderApp::SessionCreate.call(provider: @provider, attrs: attrs(coach_id: nil), created_by: admin)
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
    assert_empty pushes.select { _1.dig("recipient", "id") == owner.id }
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
    ProviderApp::SessionCreate.call(provider: @provider, attrs: attrs(coach_id: nil, starts_at: @start + 5.hours, ends_at: @start + 6.hours), created_by: @owner)
    assert_empty coach_pushes(sara)
    assert_empty coach_pushes(@owner)
  end

  test "push copy matches the plan's EN and AR lines" do
    a = client
    sub(a, package("group"))
    OutboxMessage.delete_all
    create(starts_at: @start.in_time_zone(ProviderApp::ScheduleTime::ZONE).change(hour: 17), ends_at: @start.in_time_zone(ProviderApp::ScheduleTime::ZONE).change(hour: 18))
    t = pushes.first
    assert_equal "New session at Swim Academy", t.dig("title", "en")
    assert_equal "حصة جديدة في Swim Academy", t.dig("title", "ar")
    time = ->(l) { ProviderApp::SessionTimeText.format(SessionSlot.last.starts_at, l) }
    assert_equal "Group session · #{time.(:en)} · Zayed · 6 places", t.dig("body", "en")
    assert_equal "حصة جماعية · #{time.(:ar)} · Zayed · ٦ أماكن", t.dig("body", "ar")

    c = client
    sub(c, package("private"), used: 3)
    OutboxMessage.delete_all
    create(client_id: c.id, kind: "private", capacity: 1, starts_at: @start + 1.day, ends_at: @start + 1.day + 1.hour)
    b = pushes.first
    slot = SessionSlot.order(:created_at).last
    assert_equal "Omar booked you a private session", b.dig("title", "en")
    assert_equal "Omar حجز لك حصة خاصة", b.dig("title", "ar")
    assert_equal "#{ProviderApp::SessionTimeText.format(slot.starts_at, :en)} · Zayed. 1 session used from your package — 4 left.", b.dig("body", "en")
    assert_equal "#{ProviderApp::SessionTimeText.format(slot.starts_at, :ar)} · Zayed. تم استخدام حصة من باقتك — متبقٍ ٤.", b.dig("body", "ar")
  end

  def advisory_locks = SessionSlot.connection.select_values("SELECT objid FROM pg_locks WHERE locktype = 'advisory' AND pid = pg_backend_pid()")

  test "create takes a per-coach lock, the same one for a NULL coach and the owner" do
    assert_empty advisory_locks
    create
    assert_equal 1, advisory_locks.uniq.size
    create(starts_at: @start + 2.hours, ends_at: @start + 3.hours, coach_id: @owner.id)
    assert_equal 1, advisory_locks.uniq.size
    sara = GymUser.create!(provider: @provider, name: "Sara", phone: "+201012370001", password_hash: HASH, coaches: true, status: "active")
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

  test "group copy says 1 place and leaves digits in names alone" do
    @branch.update!(name: "Mall 2")
    a = client
    sub(a, package("group"))
    OutboxMessage.delete_all
    create(capacity: 1)
    t = pushes.first
    assert_match(/ · Mall 2 · 1 place\z/, t.dig("body", "en"))
    assert_match(/ · Mall 2 · مكان واحد\z/, t.dig("body", "ar"))
  end

  test "arabic places grammar: 1, 2, 3-10 and 11+" do
    sub(client, package("group"))
    { 1 => "مكان واحد", 2 => "مكانان", 5 => "٥ أماكن", 12 => "١٢ مكانًا" }.each_with_index do |(cap, phrase), i|
      OutboxMessage.delete_all
      create(capacity: cap, starts_at: @start + i.days, ends_at: @start + i.days + 1.hour)
      assert pushes.first.dig("body", "ar").end_with?(" · #{phrase}"), "capacity #{cap}: #{pushes.first.dig('body', 'ar')}"
    end
  end

  test "an unassigned coach is refused and no slot is made" do
    sara = GymUser.create!(provider: @provider, name: "Sara", phone: "+201012370001", password_hash: HASH, coaches: true, status: "active")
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

  test "a client whose package ends before the session is not told about it" do
    sub(client, package("group"), ends_at: 1.day.from_now)
    sub(client, package("group"))
    assert_equal 1, create[:notified]
  end
end
