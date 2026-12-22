require "test_helper"
require "support/notify_compare"
require "support/old_notify/give_session_orchestrator"
require "support/old_notify/move_session_orchestrator"

# TEMPORARY (notification service, Task 11a; remove in Task 15). A session given to another coach or moved (R28-R33) the old way
# (pushes, emails and WhatsApp rows written by Rails, test/support/old_notify/) against the new way (`notify` rows, Node's
# src/notify/catalog/sessions.ts), both sent through the real Node workers with every outside sender captured. Any difference fails.
# Skipped unless NOTIFY_COMPARE is set: see test/support/notify_compare.rb.
class SessionChangedCompareTest < ActiveSupport::TestCase
  include NotifyCompare::TestCase

  # Every table giving or moving a session changes (SessionChangeWriter), parents first.
  TOUCHES = %w[session_slots bookings subscriptions payments session_replacement_requests].freeze

  # ---- building blocks, on the compare database (committed) ----

  def phone = "+2010#{rand(10**8).to_s.rjust(8, "0")}"

  def device(owner_type, owner_id, language)
    DeviceToken.create!(owner_type: owner_type, owner_id: owner_id, token: "ExponentPushToken[cmp-#{SecureRandom.uuid}]", platform: "android", language: language)
  end

  # An academy (or gym) with two branches, an owner and two coaches, Sara and Omar, who may take clients. `devices`: the staff's phones.
  def make_place(kind: "academy", devices: true)
    tag = SecureRandom.hex(3)
    place = Provider.create!(name: "Cmp #{kind} #{tag}", kind: kind, status: "approved")
    branch = Branch.create!(provider: place, name: "Branch #{tag}", status: "active")
    other = Branch.create!(provider: place, name: "Other #{tag}", status: "active")
    staff = { owner: [ "Owner #{tag}", true, "ar" ], sara: [ "Sara #{tag}", false, "en" ], omar: [ "Omar #{tag}", false, "ar" ] }.transform_values do |name, owner, language|
      person = GymUser.create!(provider: place, name: name, phone: phone, password_hash: "x", is_owner: owner, status: "active", coaches: true, approval_status: "approved")
      device("provider", person.id, language) if devices
      person
    end
    { place: place, branch: branch, other: other, **staff }
  end

  def make_slot(at, kind: "group", coach: @at[:sara], place: @at)
    SessionSlot.create!(provider: place[:place], branch: place[:branch], coach_id: coach&.id, kind: kind, starts_at: at, ends_at: at + 1.hour,
                        capacity: kind == "group" ? 20 : 1)
  end

  # A client. `languages`: their phones' app languages; `verified`: their phone; `email`: or none.
  def make_client(name: "Mona Ali", email: true, verified: true, languages: %w[ar])
    client = Client.create!(phone: phone, password_hash: "x", full_name: name, email: ("cmp-#{SecureRandom.hex(4)}@example.com" if email),
                            phone_verified_at: (Time.current if verified))
    languages.each { device("client", client.id, _1) }
    client
  end

  # What they bought for the place: `:package` (8, `used`, ending `ends`), `:single` (paid `amount`), or `:unpaid`.
  def bought(client, slot, what, used: 2, amount: 25_000, ends: 60.days.from_now)
    package = ProviderPackage.create!(provider_id: slot.provider_id, name: "8", duration_days: 30, price_piastres: 100) if what == :package
    sub = Subscription.create!(client: client, partner_type: "training", provider_id: slot.provider_id, provider_package: package, status: "active", price_piastres: 100,
                               commission_percent: 0, commission_piastres: 0, starts_at: 1.day.ago, ends_at: package ? ends : slot.ends_at,
                               sessions_total: (8 if package), sessions_used: (package ? used : 0))
    Payment.create!(client_id: client.id, subscription: sub, purpose: "subscription", amount_piastres: amount, provider: "paymob", status: "paid") if what == :single
    sub
  end

  def book(client, slot, sub, status: "booked")
    SessionSlot.where(id: slot.id).update_all("booked_count = booked_count + 1")
    Booking.create!(client: client, slot: slot, provider_id: slot.provider_id, subscription_id: sub.id, party_size: 1, status: status)
  end

  # The client has another session at `at`, at another place: they can't come to the new time.
  def busy_at(client, at)
    elsewhere = make_place(devices: false)
    slot = make_slot(at, place: elsewhere, coach: elsewhere[:sara])
    book(client, slot, bought(client, slot, :package))
  end

  def admin = AdminUser.create!(email: "cmp-#{SecureRandom.hex(4)}@coachna.app", name: "Team", password: "Secret123")

  # ---- the two actions, the old way or the new ----

  def give(mode, ctx)
    orchestrator = mode == :old ? ProviderApp::OldNotify::GiveSessionOrchestrator : ProviderApp::GiveSessionOrchestrator
    input = ProviderApp::GiveSessionInputValidator.call!(session_id: ctx[:slot].id, coach_id: ctx[:to].id, note: ctx[:note])
    orchestrator.call(provider: Provider.find(ctx[:place].id), by: ctx[:by], input: input)
  end

  # `moves`: one or more { at:, coach:, branch:, note: }, one after another.
  def move(mode, ctx)
    orchestrator = mode == :old ? ProviderApp::OldNotify::MoveSessionOrchestrator : ProviderApp::MoveSessionOrchestrator
    ctx[:moves].each do |m|
      input = ProviderApp::MoveSessionInputValidator.call!(session_id: ctx[:slot].id, starts_at: m[:at].utc.iso8601, coach_id: m[:coach]&.id,
                                                           branch_id: m[:branch]&.id, note: m[:note])
      orchestrator.call(provider: Provider.find(ctx[:place].id), by: ctx[:by], input: input)
    end
  end

  def same!(name, action, expect:, &setup)
    assert_empty NotifyCompare.case!(name, setup: setup, touches: TOUCHES, expect: expect) { |mode, ctx| send(action, mode, ctx) }
  end

  # ---- R28-R30: given to another coach ----

  test "given by the owner, with a note: both clients, the new coach and the one who had it" do
    same!("give_note", :give, expect: { inApp: 4, push: 4, email: 2, whatsapp: 2 }) do
      @at = make_place
      slot = make_slot(3.days.from_now)
      [ %w[ar], %w[en] ].each_with_index do |languages, i|
        client = make_client(name: "Client#{i} Ali", languages: languages)
        book(client, slot, bought(client, slot, i.zero? ? :package : :single))
      end
      { **@at, slot: slot, to: @at[:omar], by: @at[:owner], note: "Sara is <away> & \"ill\"" }
    end
  end

  test "given by a Tamareeno admin, without a note: the owner hears it from the team" do
    same!("give_by_admin", :give, expect: { inApp: 4, push: 4, email: 1, whatsapp: 1 }) do
      @at = make_place
      slot = make_slot(4.days.from_now + 30.minutes, kind: "private")
      client = make_client(languages: %w[en])
      book(client, slot, bought(client, slot, :package))
      { **@at, slot: slot, to: @at[:omar], by: admin, note: nil }
    end
  end

  test "given to the owner by an admin: the WhatsApp check has no coach, the owner hears it once" do
    same!("give_to_owner", :give, expect: { inApp: 3, push: 3, email: 1, whatsapp: 1 }) do
      @at = make_place
      slot = make_slot(2.days.from_now)
      client = make_client(languages: %w[ar en])
      book(client, slot, bought(client, slot, :single))
      { **@at, slot: slot, to: @at[:owner], by: admin, note: "Owner takes it" }
    end
  end

  test "given away from a removed coach: they are not told" do
    same!("give_removed_coach", :give, expect: { inApp: 3, push: 3, email: 1, whatsapp: 1 }) do
      @at = make_place
      slot = make_slot(3.days.from_now)
      client = make_client
      book(client, slot, bought(client, slot, :package))
      @at[:sara].update!(status: "removed")
      { **@at, slot: slot, to: @at[:omar], by: admin, note: nil }
    end
  end

  test "given with a held seat and a client without email or verified phone" do
    same!("give_held_bare", :give, expect: { inApp: 4, push: 4, email: 1, whatsapp: 1 }) do
      @at = make_place
      slot = make_slot(3.days.from_now)
      held = make_client(name: "Held Client")
      book(held, slot, bought(held, slot, :unpaid), status: "pending_payment")
      bare = make_client(name: "Layla", email: false, verified: false, languages: %w[en])
      book(bare, slot, bought(bare, slot, :package))
      { **@at, slot: slot, to: @at[:omar], by: @at[:owner], note: nil }
    end
  end

  # ---- R31-R33: moved ----

  def moved_place(at: 3.days.from_now, kind: "group", place_kind: "academy")
    @at = make_place(kind: place_kind)
    slot = make_slot(at, kind: kind)
    [ @at, slot ]
  end

  test "moved by the owner to another branch, with a note" do
    same!("move_branch", :move, expect: { inApp: 2, push: 2, email: 1, whatsapp: 1 }) do
      at, slot = moved_place
      client = make_client
      book(client, slot, bought(client, slot, :package))
      { **at, slot: slot, by: at[:owner], moves: [ { at: slot.starts_at + 2.days, branch: at[:other], note: "Pool closed" } ] }
    end
  end

  test "moved by the owner to another coach" do
    same!("move_coach", :move, expect: { inApp: 3, push: 3, email: 1, whatsapp: 1 }) do
      at, slot = moved_place(kind: "private")
      client = make_client(languages: %w[en])
      book(client, slot, bought(client, slot, :package))
      { **at, slot: slot, by: at[:owner], moves: [ { at: slot.starts_at + 1.day + 30.minutes, coach: at[:omar] } ] }
    end
  end

  test "choose another time: a package that ends first, beside one who comes along" do
    same!("move_package_ends", :move, expect: { inApp: 3, push: 3, email: 2, whatsapp: 2 }) do
      at, slot = moved_place(at: 2.days.from_now)
      comes = make_client(name: "Comes Along")
      book(comes, slot, bought(comes, slot, :package))
      ends = make_client(name: "Ends Soon", languages: %w[en])
      book(ends, slot, bought(ends, slot, :package, used: 4, ends: 3.days.from_now))
      { **at, slot: slot, by: at[:owner], moves: [ { at: slot.starts_at + 3.days, note: "Coach ill" } ] }
    end
  end

  test "choose another time: busy then, a single session refunded" do
    same!("move_busy_refund", :move, expect: { inApp: 2, push: 2, email: 1, whatsapp: 1 }) do
      at, slot = moved_place
      client = make_client(languages: %w[ar en])
      book(client, slot, bought(client, slot, :single, amount: 12_550))
      busy_at(client, slot.starts_at + 2.days)
      { **at, slot: slot, by: at[:owner], moves: [ { at: slot.starts_at + 2.days } ] }
    end
  end

  test "choose another time: still paying, so no email" do
    same!("move_paying", :move, expect: { inApp: 2, push: 2, whatsapp: 1 }) do
      at, slot = moved_place
      client = make_client
      book(client, slot, bought(client, slot, :unpaid), status: "pending_payment")
      busy_at(client, slot.starts_at + 1.day)
      { **at, slot: slot, by: at[:owner], moves: [ { at: slot.starts_at + 1.day, note: "New hall" } ] }
    end
  end

  test "moved by a Tamareeno admin: the owner and its coach hear it from the team" do
    same!("move_by_admin", :move, expect: { inApp: 3, push: 3, email: 1, whatsapp: 1 }) do
      at, slot = moved_place
      client = make_client
      book(client, slot, bought(client, slot, :package))
      { **at, slot: slot, by: admin, moves: [ { at: slot.starts_at + 4.hours } ] }
    end
  end

  test "moved by an admin to another coach and branch: both coaches, then the owner" do
    same!("move_admin_coach_branch", :move, expect: { inApp: 4, push: 4, email: 1, whatsapp: 1 }) do
      at, slot = moved_place
      client = make_client(languages: %w[en])
      book(client, slot, bought(client, slot, :single))
      { **at, slot: slot, by: admin, moves: [ { at: slot.starts_at + 1.day, coach: at[:omar], branch: at[:other], note: "Bigger hall" } ] }
    end
  end

  test "a gym: everyone comes along, no WhatsApp, the coach a push and no in-app row" do
    same!("move_gym", :move, expect: { inApp: 1, push: 2, email: 1 }) do
      at, slot = moved_place(place_kind: "gym")
      client = make_client
      book(client, slot, bought(client, slot, :package, ends: 3.days.from_now))
      { **at, slot: slot, by: at[:owner], moves: [ { at: slot.starts_at + 2.days } ] }
    end
  end

  test "moved twice before the worker runs: each notice states its own time, WhatsApp only for the last" do
    same!("move_twice", :move, expect: { inApp: 4, push: 4, email: 2, whatsapp: 1 }) do
      at, slot = moved_place
      client = make_client
      book(client, slot, bought(client, slot, :package))
      { **at, slot: slot, by: at[:owner], moves: [ { at: slot.starts_at + 1.day, note: "First" }, { at: slot.starts_at + 2.days, branch: at[:other] } ] }
    end
  end

  # ---- 30 random changes ----

  NOTES = [ nil, "Pool closed", "المدرب مريض", "  spaced   out  note ", "<b>x</b> & \"y\"" ].freeze

  # One session with 1 to 4 clients, given away or moved, from a seeded generator.
  def random_change(rng)
    place_kind = rng.rand < 0.2 ? "gym" : "academy"
    at, slot = moved_place(at: rng.rand(2..10).days.from_now + rng.rand(0..95) * 15.minutes, kind: %w[group private].sample(random: rng), place_kind: place_kind)
    at[:sara].update!(status: "removed") if place_kind == "academy" && rng.rand < 0.1
    moving = place_kind == "gym" || rng.rand < 0.6
    new_at = slot.starts_at + rng.rand(1..6).days + rng.rand(0..8) * 15.minutes
    rng.rand(1..(slot.kind == "group" ? 4 : 1)).times do |i|
      client = make_client(name: [ "Mona Ali", "", "  Nour  ", "Ahmed Samir" ].sample(random: rng).presence || "X#{i}",
                           email: rng.rand < 0.7, verified: rng.rand < 0.7, languages: [ [], %w[ar], %w[en], %w[ar en] ].sample(random: rng))
      what = %i[package package single unpaid].sample(random: rng)
      ends = moving && rng.rand < 0.3 ? new_at - 1.hour : 60.days.from_now
      sub = bought(client, slot, what, used: rng.rand(0..8), amount: [ 25_000, 12_550, 100 ].sample(random: rng), ends: ends)
      book(client, slot, sub, status: what == :unpaid && rng.rand < 0.5 ? "pending_payment" : "booked")
      busy_at(client, new_at) if moving && rng.rand < 0.2
    end
    by = place_kind == "gym" || rng.rand < 0.6 ? at[:owner] : admin
    note = NOTES.sample(random: rng)
    if moving
      coach = at[:omar] if place_kind == "academy" && rng.rand < 0.3
      branch = at[:other] if rng.rand < 0.3
      { **at, slot: slot, by: by, action: :move, moves: [ { at: new_at, coach: coach, branch: branch, note: note } ] }
    else
      { **at, slot: slot, by: by, action: :give, to: rng.rand < 0.2 ? at[:owner] : at[:omar], note: note }
    end
  end

  test "30 random changes: no difference" do
    seed = Integer(ENV.fetch("NOTIFY_SEED", "20261222"))
    rng = Random.new(seed)
    30.times do |i|
      assert_empty NotifyCompare.case!("change_random_#{i}", setup: -> { random_change(rng) }, touches: TOUCHES, expect: { push: 0 }) { |mode, ctx| send(ctx[:action], mode, ctx) }
    rescue NotifyCompare::Different => e
      raise NotifyCompare::Different, "seed #{seed}, case #{i}: #{e.message}"
    end
  end
end
