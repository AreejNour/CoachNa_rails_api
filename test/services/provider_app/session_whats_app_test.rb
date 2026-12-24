require "test_helper"
require "support/give_session"

# A booked session changes: the client's notification request (Node's src/notify/catalog/sessions.ts). Since the owner's decision
# of 2026-12-23 it asks for no WhatsApp, only in-app, push and email; no `whatsapp` outbox row is ever written either.
class ProviderApp::SessionWhatsAppTest < ActiveSupport::TestCase
  include ChangesSessions

  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    travel_to Time.utc(2030, 12, 1, 10, 0)
    @academy = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @branch = Branch.create!(provider: @academy, name: "Maadi", status: "active")
    @owner = member("Owner", "+201012380099", is_owner: true, coaches: true)
    @sara = member("Sara", "+201012380001")
    @omar = member("Omar", "+201012380002")
    # A session goes only to a coach who teaches its sport.
    [ @owner, @sara, @omar ].each { CoachBranch.create!(gym_user: _1, branch: @branch) && give_sports(_1, "swimming") }
    @start = Time.utc(2030, 12, 15, 15, 0)
    @slot = SessionSlot.create!(provider: @academy, branch: @branch, kind: "group", sport_id: sport_id("swimming"), starts_at: @start, ends_at: @start + 1.hour,
                                capacity: 3, coach_id: @sara.id)
    @nour = book("Nour Ali", "+201088810001", "nour@example.com")
    @mona = book("Mona Said", "+201088810002", nil)
    @admin = AdminUser.create!(email: "admin@coachna.app", name: "Admin", password: "Secret123")
  end

  teardown { travel_back }

  def member(name, phone, **attrs)
    GymUser.create!(provider: @academy, name: name, phone: phone, password_hash: HASH, status: "active", **attrs)
  end

  def book(name, phone, email)
    client = Client.create!(phone: phone, password_hash: HASH, full_name: name, email: email)
    Booking.create!(client: client, slot: @slot, provider: @academy, subscription_id: SecureRandom.uuid, party_size: 1, status: "booked")
    client
  end

  def messages = OutboxMessage.where(kind: "whatsapp").map(&:payload)
  # A client's channels are one notification request (Node's src/notify/catalog/sessions.ts).
  def requests(type) = OutboxMessage.where(kind: "notify").order(:created_at).map(&:payload).select { _1["type"] == type }
  def cancelled_requests = requests("session.cancelled.client")

  test "a cancelled session: one message per client, with or without an email address, and no WhatsApp" do
    cancel_session(@academy, @slot, by: @admin, reason: "Pool closed", leaving: true)
    assert_empty messages
    requests = cancelled_requests
    assert_equal [ @nour.id, @mona.id ].sort, requests.map { _1.dig("to", "id") }.sort
    assert(requests.all? { !_1["channels"].include?("whatsapp") && _1.dig("to", "type") == "client" })
    assert_equal({ "startsAt" => "2030-12-15T15:00:00.000Z", "coachId" => @sara.id, "reason" => "Pool closed", "chooseInstead" => false },
                 requests.first["facts"])
  end

  test "a moved session says both times and the time it is now at" do
    move_session(@academy, @slot, by: @owner, at: "2030-12-16T15:00:00Z")
    assert_empty messages
    moved = requests("session.rescheduled.client")
    assert_equal 2, moved.size
    assert(moved.all? { _1["channels"] == %w[in_app push email] })
    # The message states the new time, `startsAt` (Node src/notify/catalog/sessions.ts).
    assert_equal({ "startsAt" => "2030-12-16T15:00:00.000Z", "oldStartsAt" => "2030-12-15T15:00:00.000Z", "oldBranchId" => @branch.id, "coachId" => @sara.id },
                 moved.first["facts"])
  end

  test "another coach: both names and who has it now, and the owner is stored as no coach" do
    give_session(@academy, @slot, by: @owner, to: @omar, note: "Sara is away")
    assert_empty messages
    given = requests("session.coach_changed.client")
    assert_equal 2, given.size
    assert(given.all? { _1["channels"] == %w[in_app push email] })
    assert_equal({ "startsAt" => "2030-12-15T15:00:00.000Z", "branchId" => @branch.id, "coachId" => @omar.id, "newCoachId" => @omar.id,
                   "oldCoachName" => "Sara", "note" => "Sara is away" }, given.first["facts"])

    OutboxMessage.delete_all
    give_session(@academy, @slot.reload, by: @omar, to: @owner)
    facts = requests("session.coach_changed.client").first["facts"]
    assert_not facts.key?("coachId")
    assert_equal [ @owner.id, "Omar" ], facts.values_at("newCoachId", "oldCoachName")
  end

  test "the outbox never holds a phone number" do
    cancel_session(@academy, @slot, by: @admin, leaving: true)
    assert_no_match(/2010888/, OutboxMessage.all.map(&:payload).to_json)
  end

  test "a gym's clients get what they got before" do
    @academy.update!(kind: "gym")
    give_sports(@academy)
    cancel_session(@academy, @slot, by: @owner)
    assert_empty messages
    # The catalog entry sends a gym's client no WhatsApp (src/notify/catalog/sessions.test.ts); the email still goes.
    assert_equal 2, cancelled_requests.size
  end

  test "a moved gym session asks for no WhatsApp" do
    @academy.update!(kind: "gym")
    give_sports(@academy)
    move_session(@academy, @slot, by: @owner, at: "2030-12-16T15:00:00Z")
    assert_equal [ %w[in_app push email] ] * 2, requests("session.rescheduled.client").map { _1["channels"] }
  end

  test "a change that is refused writes nothing" do
    @slot.update_columns(starts_at: 1.hour.ago)
    assert_raises(ApiError) { cancel_session(@academy, @slot, by: @owner) }
    assert_empty messages
    assert_empty cancelled_requests
  end
end
