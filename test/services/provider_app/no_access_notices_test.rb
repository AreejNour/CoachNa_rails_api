require "test_helper"

# A2, adapted to the notification service (2026-12-23): Node's worker sends a notice meant for a coach without app access to
# the owner ("For Sara: …"), unless the owner already knows (`knownTo`). Rails only has to say who already knows: the gym
# user who acted, and the other staff told about the same thing in the same write.
class ProviderApp::NoAccessNoticesTest < ActionDispatch::IntegrationTest
  HASH = CoachApp::Password.digest("Demo@12345")
  START = "2030-12-15T15:00:00.000Z".freeze

  setup do
    CoachApp::QueuePublisher.adapter = CoachApp::QueuePublisher::TestAdapter.new
    @academy = give_sports(Provider.create!(name: "Access Academy", kind: "academy", status: "approved"), "swimming")
    @branch = Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner", phone: "+201012371099", password_hash: HASH, is_owner: true, status: "active")
    @sara = GymUser.create!(provider: @academy, name: "Sara", phone: "+201012371001", password_hash: HASH, status: "active")
    @omar = GymUser.create!(provider: @academy, name: "Omar", phone: "+201012371002", password_hash: HASH, status: "active")
    @sara.update_columns(app_access: false)
    [ @owner, @sara, @omar ].each { give_sports(_1, "swimming") && CoachBranch.create!(gym_user: _1, branch: @branch) }
    @owner_headers = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
  end
  teardown { CoachApp::QueuePublisher.adapter = nil }

  def staff(to, slot_id: SecureRandom.uuid, **extra)
    { type: "session.cancelled.staff", channels: %w[in_app push], to: { type: "provider", id: to.id }, refs: { slotId: slot_id },
      facts: { startsAt: START }, **extra }
  end

  def payloads(ids) = OutboxMessage.where(id: ids).index_by(&:id).values_at(*ids).map(&:payload)
  def requests_to(user) = OutboxMessage.where(kind: "notify").map(&:payload).select { _1.dig("to", "id") == user.id }

  test "call! carries known_to as knownTo, checked as a list of ids" do
    id = Notify.call!(**staff(@sara, known_to: [ @owner.id ]))
    assert_equal [ @owner.id ], OutboxMessage.find(id).payload["knownTo"]
    assert_raises(Notify::Invalid) { Notify.call!(**staff(@sara, known_to: [ "x" ])) }
    assert_not OutboxMessage.find(Notify.call!(**staff(@sara))).payload.key?("knownTo")
  end

  test "many!: staff told about the same thing together know each other" do
    slot = SecureRandom.uuid
    ids = Notify.many!([ staff(@owner, slot_id: slot), staff(@sara, slot_id: slot), staff(@omar) ])
    owner, sara, omar = payloads(ids)
    assert_equal [ @sara.id ], owner["knownTo"]
    assert_equal [ @owner.id ], sara["knownTo"]
    assert_not omar.key?("knownTo")
  end

  test "many!: a broad shared id (clientId of client.left) is not the same thing (review M2)" do
    client_id = SecureRandom.uuid
    ids = Notify.many!([ @owner, @sara ].map do |user|
      { type: "client.left", channels: %w[in_app push], to: { type: "provider", id: user.id }, refs: { clientId: client_id }, facts: { sessions: 2 } }
    end)
    assert_equal [ false, false ], payloads(ids).map { _1.key?("knownTo") }
  end

  test "rows: the same, each a microsecond after the one before" do
    slot = SecureRandom.uuid
    now = Time.zone.parse("2030-01-01T10:00:00Z")
    rows = Notify.rows([ staff(@owner, slot_id: slot), staff(@sara, slot_id: slot, known_to: [ @omar.id ]) ], at: now)
    assert_equal [ now, now + Rational(1, 1_000_000) ], rows.pluck(:created_at)
    assert_equal [ [ @sara.id ], [ @omar.id, @owner.id ] ], rows.map { _1[:payload]["knownTo"] }
  end

  test "the owner cancels Sara's session: the request for Sara says the owner knows" do
    slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @branch, kind: "private", coach: @sara,
                               starts_at: Time.utc(2030, 12, 15, 15), ends_at: Time.utc(2030, 12, 15, 16), capacity: 3)
    post "/provider/sessions/#{slot.id}/cancel", params: {}, headers: @owner_headers, as: :json
    assert_response :ok
    assert_equal [ [ @owner.id ] ], requests_to(@sara).map { _1["knownTo"] }
  end

  test "the owner gives Omar's session to Sara: the request for Sara says the owner knows" do
    slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @branch, kind: "private", coach: @omar,
                               starts_at: Time.utc(2030, 12, 15, 15), ends_at: Time.utc(2030, 12, 15, 16), capacity: 3)
    post "/provider/sessions/#{slot.id}/coach", params: { coachId: @sara.id }, headers: @owner_headers, as: :json
    assert_response :ok
    assert_includes requests_to(@sara).first["knownTo"], @owner.id
  end

  test "a session the owner adds for Sara: the request for Sara says the owner knows" do
    notice = ProviderApp::SessionCreate.send(:coach_notice, @academy,
                                             SessionSlot.new(id: SecureRandom.uuid, coach_id: @sara.id, starts_at: Time.utc(2030, 12, 15, 15)), @owner)
    assert_equal [ @owner.id ], notice[:known_to]
  end

  test "the admin ends a purchase: each coach's request says the owner knows (the owner gets the whole list)" do
    client = Client.create!(phone: "+201088871001", password_hash: HASH, full_name: "Mona")
    subscription = Subscription.create!(client: client, provider_id: @academy.id, partner_type: "training", status: "active", price_piastres: 1,
                                        commission_percent: 0, commission_piastres: 0, starts_at: Time.current, ends_at: 30.days.from_now)
    # Omar's session first, so the owner's request names Omar's booking and shares no ref with Sara's.
    seats = [ [ @omar, 5 ], [ @sara, 10 ] ].map do |coach, days|
      slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @branch, kind: "private", coach: coach,
                                 starts_at: days.days.from_now, ends_at: days.days.from_now + 1.hour, capacity: 3)
      [ Booking.create!(client: client, slot: slot, provider: @academy, subscription_id: subscription.id, party_size: 1, status: "booked"), slot ]
    end
    Admin::SubscriptionCancellation.send(:tell_staff!, subscription, seats)
    assert_equal [ [ @owner.id ] ], requests_to(@sara).map { _1["knownTo"] }
  end
end
