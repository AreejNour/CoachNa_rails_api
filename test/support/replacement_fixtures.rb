# Shared setup for the private-cancel-and-replace tests: an academy with an owner and a coach, and
# helpers that build a cancelled booking with its replacement request (the Node API writes the
# client's requests; Rails writes the coach's).
module ReplacementFixtures
  HASH = "$2a$12$gVjeJT.E1dAjYIbStBByCenFyH2u990j7idUMYXH14rsKJ0/xIc8S".freeze

  def build_academy
    @academy = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @branch = Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = GymUser.create!(provider: @academy, name: "Owner Omar", phone: "+201012370099", password_hash: HASH, is_owner: true, status: "active")
    @sara = GymUser.create!(provider: @academy, name: "Sara Coach", phone: "+201012370001", password_hash: HASH, status: "active")
    @lina = GymUser.create!(provider: @academy, name: "Lina Coach", phone: "+201012370002", password_hash: HASH, status: "active")
    [ @sara, @lina ].each { give_sports(_1, "swimming") }
    @seq = 0
  end

  def auth(user) = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(user.id)}" }

  def make_client(name = "Nour Ali")
    @seq += 1
    Client.create!(phone: format("+2010777%05d", @seq), password_hash: HASH, full_name: name, email: "c#{@seq}@example.com")
  end

  def make_sub(client, package: true, used: 3, total: 8, ends_at: 40.days.from_now, status: "active")
    Subscription.create!(client: client, coach: nil, partner_type: "training", provider_id: @academy.id,
                         provider_package_id: (SecureRandom.uuid if package), status: status, price_piastres: 80_000,
                         commission_percent: 10, commission_piastres: 8_000, starts_at: 10.days.ago, ends_at: ends_at,
                         sessions_total: (total if package), sessions_used: (package ? used : 0))
  end

  def pay(sub, **attrs)
    Payment.create!({ client_id: sub.client_id, purpose: "subscription", subscription_id: sub.id, amount_piastres: 25_000,
                      provider: "paymob", status: "paid", paid_at: Time.current }.merge(attrs))
  end

  # A cancelled private session + its pending replacement request. `by` is "client" (slot stays open and empty,
  # the booking records the client cancel) or "staff" (slot cancelled).
  def make_request(client:, sub:, by: "client", coach: nil, orig_start: 3.days.from_now.change(usec: 0), new_start: 5.days.from_now.change(usec: 0),
                   early: true, status: "pending", note: nil)
    slot = SessionSlot.create!(provider: @academy, branch: @branch, coach_id: coach&.id, kind: "private", starts_at: orig_start,
                               ends_at: orig_start + 1.hour, capacity: 1, booked_count: by == "client" ? 0 : 1,
                               status: by == "client" ? "open" : "cancelled", cancelled_at: (Time.current if by == "staff"),
                               audience: "women", sport_id: sport_id("swimming"))
    booking = Booking.create!(client: client, slot: slot, provider: @academy, subscription_id: sub.id, party_size: 1,
                              status: "cancelled", cancelled_by: by, cancelled_at: Time.current)
    SessionReplacementRequest.create!(booking_id: booking.id, provider_id: @academy.id, client_id: client.id,
                                      requested_by_type: by, requested_by_id: by == "client" ? client.id : (coach || @owner).id,
                                      starts_at: new_start, ends_at: new_start + 1.hour, note: note, status: status, early: early,
                                      cancel_kind: by)
  end

  # The notification requests written (Notify), oldest first: the Node catalog words them when it sends them
  # (src/notify/catalog/replacements.ts, whose tests hold the words).
  def asked = OutboxMessage.where(kind: "notify").order(:created_at).map(&:payload)
  def staff_pushes = asked.select { _1.dig("to", "type") == "provider" }
  def client_notes(client, type = nil) = asked.select { _1["to"] == { "type" => "client", "id" => client.id } && (type.nil? || _1["type"] == type) }
end
