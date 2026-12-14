require "test_helper"

# The WhatsApp message beside the push and the email when a booked session changes. Rails only writes
# the outbox row; the Node worker finds the phone, the language and the template.
class ProviderApp::SessionWhatsAppTest < ActiveSupport::TestCase
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  setup do
    travel_to Time.utc(2030, 12, 1, 10, 0)
    @academy = Provider.create!(name: "Swim Academy", kind: "academy", status: "approved", sports: %w[swimming])
    @branch = Branch.create!(provider: @academy, name: "Maadi", status: "active")
    @owner = member("Owner", "+201012380099", is_owner: true, coaches: true)
    @sara = member("Sara", "+201012380001")
    @omar = member("Omar", "+201012380002")
    [ @owner, @sara, @omar ].each { CoachBranch.create!(gym_user: _1, branch: @branch) }
    @start = Time.utc(2030, 12, 15, 15, 0)
    @slot = SessionSlot.create!(provider: @academy, branch: @branch, kind: "group", starts_at: @start, ends_at: @start + 1.hour,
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

  test "a cancelled session: one message per client, with or without an email address" do
    ProviderApp::SessionCancellation.call(provider: @academy, slot: @slot, cancelled_by: @admin, reason: "Pool closed", coach_leaving: true)
    assert_equal [ @nour.id, @mona.id ].sort, messages.map { _1.dig("recipient", "id") }.sort
    message = messages.first
    assert_equal "session_cancelled", message["template"]
    assert_equal "client", message.dig("recipient", "type")
    assert_equal @slot.id, message["slotId"]
    assert_equal({ "kind" => "group", "branchName" => "Maadi", "providerName" => "Swim Academy", "reason" => "Pool closed" },
                 message["data"].slice("kind", "branchName", "providerName", "reason"))
    assert_equal "Sun 15 Dec, 5:00 PM", message.dig("data", "whenEn")
  end

  test "a moved session says both times and the time it is now at" do
    ProviderApp::SessionReschedule.call(provider: @academy, slot: @slot, moved_by: @owner, starts_at: "2030-12-16T15:00:00Z")
    assert_equal 2, messages.size
    message = messages.first
    assert_equal "session_rescheduled", message["template"]
    assert_equal Time.utc(2030, 12, 16, 15), Time.iso8601(message["startsAt"])
    assert_equal "Sun 15 Dec, 5:00 PM", message.dig("data", "oldWhenEn")
    assert_equal "Mon 16 Dec, 5:00 PM", message.dig("data", "newWhenEn")
  end

  test "another coach: both names and who has it now, and the owner is stored as no coach" do
    ProviderApp::SessionCoachChange.call(provider: @academy, slot: @slot, changed_by: @owner, coach_id: @omar.id, note: "Sara is away")
    message = messages.first
    assert_equal 2, messages.size
    assert_equal "session_coach_changed", message["template"]
    assert_equal @omar.id, message["coachId"]
    assert_equal @start, Time.iso8601(message["startsAt"])
    assert_equal %w[Omar Sara], message["data"].values_at("newCoachName", "oldCoachName")

    OutboxMessage.where(kind: "whatsapp").delete_all
    ProviderApp::SessionCoachChange.call(provider: @academy, slot: @slot.reload, changed_by: @omar, coach_id: @owner.id)
    assert messages.first.key?("coachId")
    assert_nil messages.first["coachId"]
  end

  test "the outbox never holds a phone number" do
    ProviderApp::SessionCancellation.call(provider: @academy, slot: @slot, cancelled_by: @admin, coach_leaving: true)
    assert_no_match(/2010888/, messages.to_json)
  end

  test "a gym's clients get what they got before" do
    @academy.update!(kind: "gym", sports: [])
    ProviderApp::SessionCancellation.call(provider: @academy, slot: @slot, cancelled_by: @owner)
    assert_empty messages
    assert_equal 1, OutboxMessage.where(kind: "email").count
  end

  test "a change that is refused writes nothing" do
    @slot.update_columns(starts_at: 1.hour.ago)
    assert_raises(ApiError) { ProviderApp::SessionCancellation.call(provider: @academy, slot: @slot, cancelled_by: @owner) }
    assert_empty messages
  end
end
