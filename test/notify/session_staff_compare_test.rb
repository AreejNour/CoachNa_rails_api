require "test_helper"
require "support/notify_compare"
require "support/old_notify/session_create"
require "support/old_notify/subscription_cancellation"

# TEMPORARY (notification service, Task 12b; remove in Task 15). R21 "a client's sessions went with their purchase"
# (Admin::SubscriptionCancellation) and R22-R24 "a session added" (ProviderApp::SessionCreate: to its coach, to a client booked
# straight in, to the clients it suits), the old way (pushes written by Rails, test/support/old_notify/) against the new way
# (`notify` rows, Node's src/notify/catalog/session-staff.ts), both sent through the real Node workers with every outside sender
# captured. Any difference fails. Skipped unless NOTIFY_COMPARE is set: see test/support/notify_compare.rb.
class SessionStaffCompareTest < ActiveSupport::TestCase
  include NotifyCompare::TestCase

  # Every table adding a session or ending a purchase changes, parents first.
  TOUCHES = %w[session_slots bookings subscriptions].freeze

  # ---- building blocks, on the compare database (committed) ----

  def phone = "+2010#{rand(10**8).to_s.rjust(8, "0")}"

  def device(owner_type, owner_id, language)
    DeviceToken.create!(owner_type: owner_type, owner_id: owner_id, token: "ExponentPushToken[cmp-#{SecureRandom.uuid}]", platform: "android", language: language)
  end

  def staff(place, name, owner: false, devices: %w[ar], **extra)
    user = GymUser.create!(provider: place, name: name, phone: phone, password_hash: "x", is_owner: owner, coaches: true,
                           approval_status: "approved", status: "active", **extra)
    devices.each { device("provider", user.id, _1) }
    user
  end

  # A place (academy, private coach `trainer` or gym) with an active branch, its owner Omar and, but for a private coach, coaches
  # Sara and Lina; each assigned to the branch. `devices`: the staff's phones.
  def make_place(kind: "academy", status: "approved", devices: %w[ar])
    tag = SecureRandom.hex(3)
    place = Provider.create!(name: "Cmp #{kind} #{tag}", kind: kind, status: status)
    branch = Branch.create!(provider: place, name: "Branch #{tag}", status: "active")
    people = { owner: staff(place, "Omar Hassan #{tag}", owner: true, devices: devices) }
    unless kind == "trainer"
      people[:sara] = staff(place, "Sara  Adel", devices: devices.reverse)
      people[:lina] = staff(place, "Lina", devices: [])
    end
    people.each_value { _1.coach_branches.create!(branch_id: branch.id) }
    { place: place, branch: branch, **people }
  end

  # A client. `languages`: their phones' app languages.
  def make_client(name: "Mona Ali", languages: %w[ar])
    client = Client.create!(phone: phone, password_hash: "x", full_name: name, phone_verified_at: Time.current)
    languages.each { device("client", client.id, _1) }
    client
  end

  def make_child(client, name: "Ali") = ClientChild.create!(client_id: client.id, first_name: name, date_of_birth: "2017-01-01", gender: "male")

  # A package of `kind` sessions (group or private) for the client, or their child, with `used` of `total` taken.
  def package(place, client, kind, child: nil, used: 2, total: 8, ends_at: 60.days.from_now)
    pkg = ProviderPackage.create!(provider_id: place.id, name: "#{kind} 8", duration_days: 30, price_piastres: 100, session_count: total, booking_type: kind)
    Subscription.create!(client: client, child_id: child&.id, partner_type: "training", provider_id: place.id, provider_package_id: pkg.id, status: "active",
                         price_piastres: 100, commission_percent: 0, commission_piastres: 0, starts_at: 1.day.ago, ends_at: ends_at,
                         sessions_total: total, sessions_used: used)
  end

  def admin = AdminUser.create!(email: "cmp-#{SecureRandom.hex(4)}@coachna.app", name: "Team", password: "Secret123")

  # ---- R22-R24: adding a session ----

  # The session's id is fixed, so both runs tell about the same id (the old run's session is taken away before the new run).
  def session_attrs(at, kind: "group", coach: nil, capacity: nil, audience: "mixed")
    { id: SecureRandom.uuid, branch_id: @at[:branch].id, coach_id: coach&.id, kind: kind, starts_at: at, ends_at: at + 1.hour,
      capacity: capacity || (kind == "group" ? 6 : 1), audience: audience }
  end

  def add(mode, ctx)
    service = mode == :old ? ProviderApp::OldNotify::SessionCreate : ProviderApp::SessionCreate
    service.call(provider: Provider.find(ctx[:place].id), attrs: ctx[:attrs], created_by: ctx[:by], client_id: ctx[:client_id])
  end

  def same_add!(name, expect:, &setup)
    assert_empty NotifyCompare.case!(name, setup: setup, touches: TOUCHES, expect: expect) { |mode, ctx| add(mode, ctx) }
  end

  test "R22 + R24: the owner adds a group session for Sara; three clients with group packages are told" do
    same_add!("added_group_for_coach", expect: { inApp: 4, push: 5 }) do
      @at = make_place
      [ %w[ar], %w[en], %w[ar en] ].each_with_index { |l, i| package(@at[:place], make_client(name: "Client#{i} Ali", languages: l), "group") }
      { place: @at[:place], by: @at[:owner], attrs: session_attrs(3.days.from_now, coach: @at[:sara], capacity: 12) }
    end
  end

  test "R24: a private session nobody is booked into, one place, and 2 and 1 places in groups" do
    same_add!("added_private_open", expect: { inApp: 2, push: 2 }) do
      @at = make_place
      2.times { |i| package(@at[:place], make_client(name: "Priv#{i}", languages: [ %w[en], %w[ar] ][i]), "private") }
      { place: @at[:place], by: @at[:owner], attrs: session_attrs(2.days.from_now + 45.minutes, kind: "private") }
    end
    [ 1, 2 ].each do |places|
      same_add!("added_group_#{places}_places", expect: { inApp: 1, push: 1 }) do
        @at = make_place
        package(@at[:place], make_client(languages: %w[ar]), "group")
        { place: @at[:place], by: @at[:owner], attrs: session_attrs(5.days.from_now, capacity: places) }
      end
    end
  end

  test "R22 + R23: Sara's private session booked straight in for a client, with what is left across two packages" do
    same_add!("added_booked_client", expect: { inApp: 2, push: 2 }) do
      @at = make_place
      client = make_client(languages: %w[en])
      package(@at[:place], client, "private", used: 3)
      package(@at[:place], client, "private", used: 6, ends_at: 90.days.from_now)
      { place: @at[:place], by: @at[:owner], client_id: client.id, attrs: session_attrs(4.days.from_now, kind: "private", coach: @at[:sara]) }
    end
  end

  test "R23: a child booked in on the child's own package; the last session of it (0 left)" do
    same_add!("added_booked_child", expect: { inApp: 2, push: 2 }) do
      @at = make_place
      client = make_client(languages: %w[ar])
      kid = make_child(client)
      package(@at[:place], client, "private", child: kid, used: 7)
      { place: @at[:place], by: @at[:owner], client_id: "#{client.id}:#{kid.id}",
        attrs: session_attrs(4.days.from_now, kind: "private", coach: @at[:sara], audience: "kids") }
    end
  end

  test "R22 + R23 by a Tamareeno admin: the owner's own session (no coach), the owner told, the client hears the owner's name" do
    same_add!("added_by_admin_for_owner", expect: { inApp: 2, push: 2 }) do
      @at = make_place
      client = make_client(languages: %w[en])
      package(@at[:place], client, "private")
      { place: @at[:place], by: admin, client_id: client.id, attrs: session_attrs(6.days.from_now, kind: "private") }
    end
  end

  test "R23 at a private coach, by the coach: no coach notice, the coach's own first name" do
    same_add!("added_trainer_booked", expect: { inApp: 1, push: 1 }) do
      @at = make_place(kind: "trainer")
      client = make_client(languages: %w[ar])
      package(@at[:place], client, "private", used: 0)
      { place: @at[:place], by: @at[:owner], client_id: client.id, attrs: session_attrs(3.days.from_now, kind: "private") }
    end
  end

  test "R24 at a gym: clients told, no coach notice" do
    same_add!("added_gym", expect: { inApp: 2, push: 2 }) do
      @at = make_place(kind: "gym")
      2.times { |i| package(@at[:place], make_client(name: "Gym#{i}", languages: %w[en]), "group") }
      { place: @at[:place], by: admin, attrs: session_attrs(2.days.from_now) }
    end
  end

  test "R22 only: a coach not yet approved gets the notice; clients are not told of their session" do
    same_add!("added_coach_waiting", expect: { inApp: 1, push: 1 }) do
      @at = make_place
      @at[:sara].update!(approval_status: "waiting")
      package(@at[:place], make_client, "group")
      { place: @at[:place], by: @at[:owner], attrs: session_attrs(3.days.from_now, coach: @at[:sara]) }
    end
  end

  # ---- R21: a purchase ended by Tamareeno ----

  def cancel(mode, ctx)
    service = mode == :old ? Admin::OldNotify::SubscriptionCancellation : Admin::SubscriptionCancellation
    service.cancel!(Subscription.find(ctx[:sub].id))
  end

  def same_cancel!(name, expect:, &setup)
    assert_empty NotifyCompare.case!(name, setup: setup, touches: TOUCHES, expect: expect) { |mode, ctx| cancel(mode, ctx) }
  end

  # The purchase's bookings, one per session: `coaches` (nil = the owner's own), a day apart from `from`.
  def booked_sessions(sub, coaches, kind: "private", from: 2.days.from_now)
    coaches.each_with_index do |coach, i|
      at = from + i.days + (i * 15).minutes
      slot = SessionSlot.create!(provider_id: sub.provider_id, branch: @at[:branch], coach_id: coach&.id, kind: kind, starts_at: at, ends_at: at + 1.hour,
                                 capacity: kind == "group" ? 6 : 1, booked_count: 1)
      Booking.create!(client_id: sub.client_id, child_id: sub.child_id, slot: slot, provider_id: sub.provider_id, subscription_id: sub.id, party_size: 1, status: "booked")
    end
  end

  test "R21: four sessions across Sara, Lina and the owner: each coach about their own, the owner about all" do
    same_cancel!("removed_four", expect: { inApp: 3, push: 2 }) do
      @at = make_place
      sub = package(@at[:place], make_client(name: "Nour Hassan"), "private")
      booked_sessions(sub, [ @at[:sara], nil, @at[:lina], @at[:sara] ])
      { sub: sub }
    end
  end

  test "R21: one group session, a child's purchase, the coach removed since: only the owner hears it" do
    same_cancel!("removed_child_removed_coach", expect: { inApp: 1, push: 1 }) do
      @at = make_place
      client = make_client
      sub = package(@at[:place], client, "group", child: make_child(client, name: "Yara"))
      booked_sessions(sub, [ @at[:sara] ], kind: "group")
      @at[:sara].update!(status: "removed")
      { sub: sub }
    end
  end

  test "R21: two and twelve sessions (the Arabic count forms)" do
    { 2 => { inApp: 2, push: 2 }, 12 => { inApp: 2, push: 2 } }.each do |n, expect|
      same_cancel!("removed_#{n}", expect: expect) do
        @at = make_place
        sub = package(@at[:place], make_client(name: "Hala"), "private", total: 16)
        booked_sessions(sub, [ @at[:sara] ] * n)
        { sub: sub }
      end
    end
  end

  test "R21 at a gym: pushes, and no in-app row for its people" do
    same_cancel!("removed_gym", expect: { push: 2 }) do
      @at = make_place(kind: "gym")
      sub = package(@at[:place], make_client, "group")
      booked_sessions(sub, [ nil, @at[:sara] ], kind: "group")
      { sub: sub }
    end
  end

  # ---- 30 random cases ----

  NAMES = [ "Mona Ali", "  Nour  ", "Ahmed Samir", "", "<b>X</b> & \"y\"" ].freeze

  def random_add(rng)
    kind = %w[academy academy trainer gym].sample(random: rng)
    @at = make_place(kind: kind, devices: [ [], %w[ar], %w[en], %w[ar en] ].sample(random: rng))
    coach = kind == "academy" ? [ nil, @at[:sara], @at[:lina] ].sample(random: rng) : nil
    by = [ @at[:owner], admin, coach || @at[:owner] ].sample(random: rng)
    at = rng.rand(2..20).days.from_now + rng.rand(0..95) * 15.minutes
    if kind != "gym" && rng.rand < 0.5
      client = make_client(name: NAMES.sample(random: rng).presence || "Z", languages: [ [], %w[ar], %w[en] ].sample(random: rng))
      kid = make_child(client, name: NAMES.sample(random: rng).presence || "Kid") if rng.rand < 0.3
      rng.rand(1..2).times { package(@at[:place], client, "private", child: kid, used: rng.rand(0..7)) }
      return { place: @at[:place], by: by, client_id: kid ? "#{client.id}:#{kid.id}" : client.id,
               attrs: session_attrs(at, kind: "private", coach: coach, audience: kid ? "kids" : "mixed") }
    end
    session_kind = kind == "gym" ? "group" : %w[group private].sample(random: rng)
    rng.rand(1..4).times do |i|
      package(@at[:place], make_client(name: NAMES.sample(random: rng).presence || "C#{i}", languages: [ [], %w[ar], %w[en], %w[ar en] ].sample(random: rng)), session_kind)
    end
    { place: @at[:place], by: by, attrs: session_attrs(at, kind: session_kind, coach: coach, capacity: [ 1, 2, 3, 10, 11, 25, 103 ].sample(random: rng)) }
  end

  def random_cancel(rng)
    kind = %w[academy academy trainer gym].sample(random: rng)
    @at = make_place(kind: kind, devices: kind == "gym" ? %w[ar] : [ [], %w[ar], %w[en] ].sample(random: rng))
    client = make_client(name: NAMES.sample(random: rng))
    kid = make_child(client, name: "Kid") if rng.rand < 0.3
    sub = package(@at[:place], client, %w[group private].sample(random: rng), child: kid, total: 20)
    coaches = kind == "trainer" ? [ nil ] : [ nil, @at[:sara], @at[:lina] ]
    booked_sessions(sub, Array.new(rng.rand(1..5)) { coaches.sample(random: rng) }, kind: %w[group private].sample(random: rng))
    @at[:sara]&.update!(status: "removed") if rng.rand < 0.2
    { sub: sub }
  end

  test "30 random cases (sessions added and purchases ended): no difference" do
    seed = Integer(ENV.fetch("NOTIFY_SEED", "20261222"))
    rng = Random.new(seed)
    30.times do |i|
      if rng.rand < 0.6
        same_add!("staff_random_#{i}", expect: { push: 0 }) { random_add(rng) }
      else
        same_cancel!("staff_random_#{i}", expect: { push: 0 }) { random_cancel(rng) }
      end
    rescue NotifyCompare::Different => e
      raise NotifyCompare::Different, "seed #{seed}, case #{i}: #{e.message}"
    end
  end
end
