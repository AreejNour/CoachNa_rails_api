require "test_helper"
require "support/notify_compare"
require "support/old_notify/cancel_session_orchestrator"
require "support/old_notify/delete_account_mapper"

# TEMPORARY (notification service, Task 10; remove in Task 15). "Session cancelled" (R34, R35, R38) the old way (pushes, emails and
# WhatsApp rows written by Rails, test/support/old_notify/) against the new way (`notify` rows, Node's src/notify/catalog/sessions.ts),
# both sent through the real Node workers with every outside sender captured. Any difference fails.
# Skipped unless NOTIFY_COMPARE is set: see test/support/notify_compare.rb.
class SessionCancelledCompareTest < ActiveSupport::TestCase
  include NotifyCompare::TestCase

  # Every table cancelling a session changes (SessionChangeWriter), parents first.
  CANCEL_TOUCHES = %w[session_slots bookings subscriptions payments session_replacement_requests].freeze
  # Every table deleting an account changes (DeleteAccountWriter), parents first.
  DELETE_TOUCHES = %w[providers gym_users availability_rules session_slots bookings provider_packages subscriptions payments provider_status_changes
                      session_replacement_requests provider_refresh_tokens device_tokens phone_verifications sport_document_files documents].freeze

  # ---- building blocks, on the compare database (committed) ----

  def phone = "+2010#{rand(10**8).to_s.rjust(8, "0")}"

  def device(owner_type, owner_id, language)
    DeviceToken.create!(owner_type: owner_type, owner_id: owner_id, token: "ExponentPushToken[cmp-#{SecureRandom.uuid}]", platform: "android", language: language)
  end

  # An academy (or gym, or private coach) with a branch, an owner and a coach, Sara. `devices`: the staff's phones.
  def make_place(kind: "academy", status: "approved", devices: true)
    tag = SecureRandom.hex(3)
    place = Provider.create!(name: "Cmp #{kind} #{tag}", kind: kind, status: status)
    branch = Branch.create!(provider: place, name: "Branch #{tag}", status: "active")
    owner = GymUser.create!(provider: place, name: "Owner #{tag}", phone: phone, password_hash: "x", is_owner: true, status: "active")
    sara = GymUser.create!(provider: place, name: "Sara #{tag}", phone: phone, password_hash: "x", status: "active")
    if devices
      device("provider", owner.id, "ar")
      device("provider", sara.id, "en")
    end
    { place: place, branch: branch, owner: owner, sara: sara }
  end

  def make_slot(at, kind: "group", coach: @at[:sara])
    SessionSlot.create!(provider: @at[:place], branch: @at[:branch], coach_id: coach&.id, kind: kind, starts_at: at, ends_at: at + 1.hour,
                        capacity: kind == "group" ? 20 : 1)
  end

  # A client. `languages`: their phones' app languages; `verified`: their phone; `email`: or none.
  def make_client(name: "Mona Ali", email: true, verified: true, languages: %w[ar])
    client = Client.create!(phone: phone, password_hash: "x", full_name: name, email: ("cmp-#{SecureRandom.hex(4)}@example.com" if email),
                            phone_verified_at: (Time.current if verified))
    languages.each { device("client", client.id, _1) }
    client
  end

  # What they bought for the place: `:package` (8, `used`), `:single` (paid `amount`), or `:unpaid` (a single session with no paid
  # payment: nothing to give back). bookings.subscription_id must name a subscription on this database.
  def bought(client, slot, what, used: 2, amount: 25_000)
    package = ProviderPackage.create!(provider_id: slot.provider_id, name: "8", duration_days: 30, price_piastres: 100) if what == :package
    sub = Subscription.create!(client: client, partner_type: "training", provider_id: slot.provider_id, provider_package: package, status: "active", price_piastres: 100,
                               commission_percent: 0, commission_piastres: 0, starts_at: 1.day.ago, ends_at: package ? 60.days.from_now : slot.ends_at,
                               sessions_total: (8 if package), sessions_used: (package ? used : 0))
    Payment.create!(client_id: client.id, subscription: sub, purpose: "subscription", amount_piastres: amount, provider: "paymob", status: "paid") if what == :single
    sub
  end

  def book(client, slot, sub, child: nil, status: "booked")
    SessionSlot.where(id: slot.id).update_all("booked_count = booked_count + 1")
    Booking.create!(client: client, child: child, slot: slot, provider_id: slot.provider_id, subscription_id: sub.id, party_size: 1, status: status)
  end

  def admin = AdminUser.create!(email: "cmp-#{SecureRandom.hex(4)}@coachna.app", name: "Team", password: "Secret123")

  # One cancellation, the old way or the new.
  def cancel(mode, ctx)
    orchestrator = mode == :old ? ProviderApp::OldNotify::CancelSessionOrchestrator : ProviderApp::CancelSessionOrchestrator
    input = ProviderApp::CancelSessionInputValidator.call!(session_id: ctx[:slot].id, reason: ctx[:reason], leaving: ctx[:leaving])
    orchestrator.call(provider: Provider.find(ctx[:place].id), by: ctx[:by], input: input)
  end

  def same_cancel!(name, expect:, &setup)
    assert_empty NotifyCompare.case!(name, setup: setup, touches: CANCEL_TOUCHES, expect: expect) { |mode, ctx| cancel(mode, ctx) }
  end

  # ---- fixed cases ----

  test "a group session with 3 clients, by the owner: packages and a refund" do
    same_cancel!("cancel_group_3", expect: { inApp: 4, push: 5, email: 3, whatsapp: 3 }) do
      @at = make_place
      slot = make_slot(3.days.from_now)
      [ [ :package, %w[ar] ], [ :package, %w[en] ], [ :single, %w[ar en] ] ].each_with_index do |(what, languages), i|
        client = make_client(name: "Client#{i} Ali", languages: languages)
        book(client, slot, bought(client, slot, what))
      end
      { **@at, slot: slot, by: @at[:owner], reason: "Pool closed", leaving: true }
    end
  end

  test "a private session" do
    same_cancel!("cancel_private", expect: { inApp: 2, push: 2, email: 1, whatsapp: 1 }) do
      @at = make_place
      slot = make_slot(4.days.from_now + 30.minutes, kind: "private")
      client = make_client(languages: %w[en])
      book(client, slot, bought(client, slot, :package, used: 5))
      { **@at, slot: slot, by: @at[:owner], reason: nil, leaving: true }
    end
  end

  test "a parent with a child's booking on the same package: told once, with what is left in the end" do
    same_cancel!("cancel_child", expect: { inApp: 2, push: 2, email: 1, whatsapp: 1 }) do
      @at = make_place
      slot = make_slot(2.days.from_now)
      client = make_client
      sub = bought(client, slot, :package, used: 3)
      book(client, slot, sub)
      kid = ClientChild.create!(client_id: client.id, first_name: "Ali", date_of_birth: "2017-01-01", gender: "male")
      book(client, slot, sub, child: kid)
      { **@at, slot: slot, by: @at[:owner], reason: "رحلة المدرسة", leaving: true }
    end
  end

  test "a single session's refund with a fraction, and the choose-instead offer" do
    same_cancel!("cancel_choose_instead", expect: { inApp: 2, push: 3, email: 1, whatsapp: 1 }) do
      @at = make_place
      slot = make_slot(5.days.from_now, kind: "private")
      client = make_client(languages: %w[ar en])
      book(client, slot, bought(client, slot, :single, amount: 12_550))
      { **@at, slot: slot, by: @at[:owner], reason: "Sick", leaving: true }
    end
  end

  test "a gym: the client gets no WhatsApp, the coach a push and no in-app row" do
    same_cancel!("cancel_gym", expect: { inApp: 1, push: 2, email: 1 }) do
      @at = make_place(kind: "gym")
      slot = make_slot(3.days.from_now)
      client = make_client
      book(client, slot, bought(client, slot, :package))
      { **@at, slot: slot, by: @at[:owner], reason: "Closed for cleaning", leaving: false }
    end
  end

  test "a client without an email address or a verified phone: in-app and push only" do
    same_cancel!("cancel_no_email_no_phone", expect: { inApp: 3, push: 3, email: 1, whatsapp: 1 }) do
      @at = make_place
      slot = make_slot(3.days.from_now)
      bare = make_client(name: "Layla", email: false, verified: false, languages: %w[en])
      book(bare, slot, bought(bare, slot, :package))
      full = make_client(name: "Nour Said")
      book(full, slot, bought(full, slot, :unpaid))
      { **@at, slot: slot, by: @at[:owner], reason: nil, leaving: true }
    end
  end

  test "cancelled by a Tamareeno admin: the owner and its coach hear it from the team" do
    same_cancel!("cancel_by_admin", expect: { inApp: 3, push: 3, email: 1, whatsapp: 1 }) do
      @at = make_place
      slot = make_slot(6.days.from_now)
      client = make_client
      book(client, slot, bought(client, slot, :single))
      { **@at, slot: slot, by: admin, reason: "Coach left", leaving: true }
    end
  end

  test "cancelled by an admin at a deactivated academy, the session the owner's own: nothing to choose instead" do
    same_cancel!("cancel_admin_deactivated", expect: { inApp: 2, push: 2, email: 1, whatsapp: 1 }) do
      @at = make_place(status: "deactivated")
      slot = make_slot(6.days.from_now, coach: nil)
      client = make_client(languages: %w[en])
      book(client, slot, bought(client, slot, :single))
      { **@at, slot: slot, by: admin, reason: nil, leaving: false }
    end
  end

  test "the session's coach was removed: they are not told, the owner hears it from the team" do
    same_cancel!("cancel_removed_coach", expect: { inApp: 2, push: 2, email: 1, whatsapp: 1 }) do
      @at = make_place
      slot = make_slot(4.days.from_now)
      client = make_client
      book(client, slot, bought(client, slot, :package))
      @at[:sara].update!(status: "removed")
      { **@at, slot: slot, by: admin, reason: "Coach left", leaving: true }
    end
  end

  # ---- a place closed by deletion (R38) ----

  # The owner deletes the account, as DeleteAccountWriterTest#rows_for does: read, decide and map, then save.
  def delete_owner(mode, owner)
    account = ProviderApp::DeleteAccountDto.new(ProviderApp::DeleteAccountContext.load(user_id: owner.id, now: Time.current))
    stopped = ProviderApp::WeeklyTimeService.new(account).stop
    mapper = mode == :old ? ProviderApp::OldNotify::DeleteAccountMapper : ProviderApp::DeleteAccountMapper
    rows = mapper.call(account, erase: ProviderApp::AccountService.new(account).erase, stopped: stopped,
                                clear: ProviderApp::SessionService.new(account).clear_ahead(stopped: stopped), packages: ProviderApp::PackageService.new(account).after_delete)
    ProviderApp::DeleteAccountWriter.save!(rows)
  end

  def closed_place(kind)
    @at = make_place(kind: kind)
    coach = kind == "academy" ? @at[:sara] : nil
    [ [ 2.days.from_now, "group" ], [ 4.days.from_now, "private" ] ].each_with_index do |(at, slot_kind), i|
      slot = make_slot(at, kind: slot_kind, coach: coach)
      client = make_client(name: "Closed#{i} Client", email: i.zero?, languages: i.zero? ? %w[ar] : %w[en])
      book(client, slot, bought(client, slot, :package, used: 8))
    end
    @at[:owner]
  end

  test "an academy closed by its owner's deletion: email and WhatsApp per booked session, named" do
    assert_empty NotifyCompare.case!("cancel_closed_academy", setup: -> { closed_place("academy") }, touches: DELETE_TOUCHES,
                                                             expect: { inApp: 2, push: 2, email: 1, whatsapp: 2 }) { |mode, owner| delete_owner(mode, owner) }
  end

  test "a private coach closed by deleting the account: never named, nor their branch" do
    assert_empty NotifyCompare.case!("cancel_closed_private", setup: -> { closed_place("trainer") }, touches: DELETE_TOUCHES,
                                                             expect: { inApp: 2, push: 2, email: 1, whatsapp: 2 }) { |mode, owner| delete_owner(mode, owner) }
  end

  # ---- 30 random sessions ----

  REASONS = [ nil, "Pool closed", "المدرب مريض", "  spaced   out  reason ", "<b>x</b> & \"y\"" ].freeze

  # One cancellable session with 1 to 4 clients, from a seeded generator. Who can cancel a session with clients in it: an academy
  # owner or admin for a leaving coach's session, a gym, or an admin at a deactivated place.
  def random_session(rng)
    kind = %w[academy gym deactivated trainer].sample(random: rng)
    place_kind = { "gym" => "gym", "trainer" => "trainer" }.fetch(kind, "academy")
    @at = make_place(kind: place_kind, status: %w[deactivated trainer].include?(kind) ? "deactivated" : "approved", devices: rng.rand < 0.8)
    # A private coach runs their own sessions (no coach_id); with clients in them only an admin cancels, once the place is deactivated.
    slot = make_slot(rng.rand(1..20).days.from_now + rng.rand(0..95) * 15.minutes, kind: %w[group private].sample(random: rng),
                     coach: (kind == "trainer" ? nil : @at[:sara]))
    rng.rand(1..(slot.kind == "group" ? 4 : 1)).times do |i|
      client = make_client(name: [ "Mona Ali", "", "  Nour  ", "Ahmed Samir" ].sample(random: rng).presence || "X#{i}",
                           email: rng.rand < 0.7, verified: rng.rand < 0.7, languages: [ [], %w[ar], %w[en], %w[ar en] ].sample(random: rng))
      sub = bought(client, slot, %i[package package single unpaid].sample(random: rng), used: rng.rand(0..8), amount: [ 25_000, 12_550, 100 ].sample(random: rng))
      book(client, slot, sub)
      next unless rng.rand < 0.3

      kid = ClientChild.create!(client_id: client.id, first_name: "Kid", date_of_birth: "2016-01-01", gender: "female")
      book(client, slot, sub, child: kid)
    end
    by = case kind
    when "deactivated", "trainer" then admin
    when "gym" then [ @at[:owner], @at[:sara] ].sample(random: rng)
    else [ @at[:owner], admin ].sample(random: rng)
    end
    { **@at, slot: slot, by: by, reason: REASONS.sample(random: rng), leaving: kind == "academy" }
  end

  test "30 random sessions with bookings: no difference" do
    seed = Integer(ENV.fetch("NOTIFY_SEED", "20261222"))
    rng = Random.new(seed)
    30.times do |i|
      same_cancel!("cancel_random_#{i}", expect: { push: 0 }) { random_session(rng) }
    rescue NotifyCompare::Different => e
      raise NotifyCompare::Different, "seed #{seed}, case #{i}: #{e.message}"
    end
  end
end
