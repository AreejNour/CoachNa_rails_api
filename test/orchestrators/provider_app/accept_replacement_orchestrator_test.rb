require "test_helper"
require "support/trips"
require "support/replacement_fixtures"

# A coach accepting a client's request for another time, the new way (the layers) against the old (Replacement.answer): from the
# same data, the same answer and the same rows saved. Ids made during the accept are compared as "new".
class ProviderApp::AcceptReplacementOrchestratorTest < ActiveSupport::TestCase
  include Trips
  include ReplacementFixtures

  UUID = /\h{8}-\h{4}-\h{4}-\h{4}-\h{12}/

  setup do
    freeze_time
    build_academy
    @client = make_client
  end

  def old_accept(request, user) = ProviderApp::Replacement.answer(provider: @academy, gym_user: user, id: request.id, action: "accept")
  def new_accept(request, user) = ProviderApp::AcceptReplacementOrchestrator.call(provider: @academy, gym_user: user, id: request.id)

  # What an accept answered and saved.
  def outcome(user, request)
    # Its own savepoint, as a request is one transaction: a refusal half way undoes what was written before it.
    answer = begin
      ActiveRecord::Base.transaction(requires_new: true) { yield }
    rescue ApiError => e
      { error: e.status, message: e.message, extra: e.extra }
    end
    { answer: answer, saved: saved, request: SessionReplacementRequest.find(request.id).attributes.slice("status", "decided_by_type", "decided_by_id", "decided_at") }
  end

  def saved
    sessions = SessionSlot.where(provider_id: @academy.id).map { _1.attributes.except("created_at", "updated_at") }
    bookings = Booking.where(provider_id: @academy.id).map { _1.attributes.except("created_at") }
    subs = Subscription.where(provider_id: @academy.id).map { _1.attributes.slice("id", "status", "ends_at", "sessions_used") }
    payments = Payment.where(client_id: @client.id).map { _1.attributes.slice("id", "status", "refund_needed_at") }
    notes = Notification.all.map { _1.attributes.slice("recipient_type", "recipient_id", "type", "title", "title_en", "body", "body_en", "data") }
    # A4 review fix 4: only the new way asks the owner to choose a coach (its own test below), so that request is left out here.
    outbox = OutboxMessage.all.reject { _1.payload["type"] == "session.needs_coach" }.map { [ _1.kind, _1.payload.except("notificationId") ] }
    [ sessions, bookings, subs, payments, notes, outbox ].map { |rows| rows.map(&:to_s).sort }
  end

  # Both ways from the same data, each undone afterwards. Ids that were there before stay; ids made by the accept read "new".
  def both(request, user = @owner)
    known = Set.new(SessionSlot.pluck(:id) + Booking.pluck(:id) + Subscription.pluck(:id) + Payment.pluck(:id) + GymUser.pluck(:id) + Client.pluck(:id) + Branch.pluck(:id) +
                    [ @academy.id ])
    [ -> { old_accept(request, user) }, -> { new_accept(request, user) } ].map do |run|
      found = undone { outcome(user, request) { run.call } }
      { answer: found[:answer], request: found[:request], sessions: found[:saved][0], bookings: found[:saved][1], subscriptions: found[:saved][2],
        payments: found[:saved][3], notifications: found[:saved][4], outbox: found[:saved][5] }.transform_values do |part|
          (part.is_a?(Array) ? part : [ part ]).map { _1.to_s.gsub(UUID) { |id| known.include?(id) ? id : "new" } }.sort
        end
    end
  end

  def undone
    result = nil
    ActiveRecord::Base.transaction(requires_new: true) do
      result = yield
      raise ActiveRecord::Rollback
    end
    result
  end

  # Only the parts that differ, so a failure can be read.
  def assert_same_both_ways(request, user = @owner, what = nil)
    old, new = both(request, user)
    return pass if old == new

    parts = old.keys.reject { old[_1] == new[_1] }.map do |part|
      "#{part}:\n  only before: #{(old[part] - new[part]).map { _1[0, 700] }}\n  only now:    #{(new[part] - old[part]).map { _1[0, 700] }}"
    end
    flunk "#{what}\n#{parts.join("\n")}"
  end

  # A booked session the client asks to move to another time.
  def move_request(new_start: 5.days.from_now.change(usec: 0), coach: @sara)
    sub = make_sub(@client)
    slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @branch, coach_id: coach&.id, kind: "private", starts_at: 3.days.from_now.change(usec: 0),
                               ends_at: 3.days.from_now.change(usec: 0) + 1.hour, capacity: 1, booked_count: 1, status: "open", audience: "women")
    booking = Booking.create!(client: @client, slot: slot, provider: @academy, subscription_id: sub.id, party_size: 1, status: "booked")
    SessionReplacementRequest.create!(booking_id: booking.id, provider_id: @academy.id, client_id: @client.id, requested_by_type: "client",
                                      requested_by_id: @client.id, starts_at: new_start, ends_at: new_start + 1.hour, status: "pending", early: true, cancel_kind: "move")
  end

  def coach_session(at:, coach: @sara, kind: "private", booked: 0, capacity: 1, **attrs)
    SessionSlot.create!({ sport_id: sport_id("swimming"), provider: @academy, branch: @branch, coach_id: coach&.id, kind: kind, starts_at: at, ends_at: at + 1.hour, capacity: capacity,
                          booked_count: booked, status: "open", audience: "women" }.merge(attrs))
  end

  test "a new session, for a package and for a single session with its payment" do
    assert_same_both_ways(make_request(client: @client, sub: make_sub(@client), coach: @sara), @sara, "package")
    single = make_sub(@client, package: false, status: "ended", ends_at: 1.day.ago)
    pay(single)
    assert_same_both_ways(make_request(client: @client, sub: single, coach: @sara), @sara, "single")
  end

  test "the refusals, in the same order" do
    new_start = 5.days.from_now.change(usec: 0)
    coach_session(at: new_start, kind: "group", capacity: 5)
    assert_same_both_ways(make_request(client: @client, sub: make_sub(@client), coach: @sara), @sara, "coach busy")
    assert_same_both_ways(make_request(client: @client, sub: make_sub(@client, ends_at: 4.days.from_now), coach: @lina), @lina, "after package ends")
    %w[cancelled payment_failed pending_payment].each do |status|
      assert_same_both_ways(make_request(client: @client, sub: make_sub(@client, status: status), coach: @lina), @lina, status)
    end
    assert_same_both_ways(make_request(client: @client, sub: make_sub(@client), coach: @lina, new_start: 40.days.from_now.change(usec: 0)), @lina, "invalid time")
    @lina.update_columns(approval_status: "waiting")
    assert_same_both_ways(make_request(client: @client, sub: make_sub(@client), coach: @lina), @lina, "coach not approved")
  end

  test "the owner's sessions with no coach, and the session's own slot" do
    new_start = 5.days.from_now.change(usec: 0)
    coach_session(at: new_start, coach: nil, booked: 1)
    assert_same_both_ways(make_request(client: @client, sub: make_sub(@client)), @owner, "owner's NULL-coach clash")
    own = make_request(client: @client, sub: make_sub(@client), coach: @lina, orig_start: new_start + 30.minutes, new_start: new_start)
    assert_same_both_ways(own, @lina, "own empty slot over the new time is cancelled")
    own.booking.slot.update_columns(booked_count: 1)
    assert_same_both_ways(own, @lina, "own slot somebody booked clashes")
  end

  test "moves: to the coach's open slot, to a one-off, to a taken slot, and the guards" do
    new_start = 5.days.from_now.change(usec: 0)
    target = coach_session(at: new_start)
    assert_same_both_ways(move_request(new_start: new_start), @sara, "to the open slot")
    target.update_columns(booked_count: 1)
    assert_same_both_ways(move_request(new_start: new_start), @sara, "the slot is taken")
    assert_same_both_ways(move_request(new_start: 6.days.from_now.change(usec: 0)), @sara, "a one-off")
    gone = move_request(new_start: 7.days.from_now.change(usec: 0))
    gone.booking.slot.update_columns(status: "cancelled")
    assert_same_both_ways(gone, @sara, "its session is gone")
  end

  test "too late, already answered, someone else's, and a staff proposal" do
    assert_same_both_ways(make_request(client: @client, sub: make_sub(@client), coach: @sara, new_start: 30.minutes.from_now.change(usec: 0)), @sara, "expired")
    done = make_request(client: @client, sub: make_sub(@client), coach: @sara)
    new_accept(done, @sara)
    assert_same_both_ways(done, @sara, "accepted already")
    assert_same_both_ways(make_request(client: @client, sub: make_sub(@client), coach: @sara), @lina, "another coach's")
    assert_same_both_ways(make_request(client: @client, sub: make_sub(@client), by: "staff", coach: @sara), @sara, "a staff proposal")
  end

  test "the same on random requests" do
    random = Random.new(5)
    30.times do |i|
      coach = [ @sara, @lina, nil ].sample(random: random)
      new_start = random.rand(2..20).days.from_now.change(hour: 6 + random.rand(12), min: 0, usec: 0)
      random.rand(0..2).times { coach_session(at: new_start + random.rand(-2..2).hours, coach: [ coach, @lina ].sample(random: random), booked: random.rand(0..1)) }
      request = if random.rand < 0.3
                  move_request(new_start: new_start, coach: coach)
      else
                  sub = make_sub(@client, package: random.rand < 0.7, status: %w[active active ended].sample(random: random))
                  make_request(client: @client, sub: sub, coach: coach, new_start: new_start, orig_start: new_start - random.rand(-3..3).hours)
      end
      user = coach || @owner
      assert_same_both_ways(request, [ user, @owner ].sample(random: random), "random #{i}")
    end
  end

  test "the comparison sees a mistake" do
    request = make_request(client: @client, sub: make_sub(@client), coach: @sara)
    real = ProviderApp::ReplacementWriter.method(:save!)
    # The client is told in the wrong time text: only the new way's notification request differs.
    broken = ->(plan, by:) { real.call(plan.with(notice: plan.notice.merge(facts: { clock: "node" })), by: by) }
    old, new = swap_method(ProviderApp::ReplacementWriter, :save!, broken) { both(request, @sara) }
    assert_not_equal old, new
  end

  test "as many queries with one other session of the coach as with thirty, and far fewer than before" do
    counts = [ 1, 30 ].map do |n|
      n.times { |i| coach_session(at: (10 + i).days.from_now.change(hour: 8)) }
      request = make_request(client: @client, sub: make_sub(@client), coach: @sara, new_start: ((n % 7) + 3).days.from_now.change(hour: 15, usec: 0))
      trips { new_accept(request, @sara) }.size
    end
    assert_equal counts.first, counts.last
    request = make_request(client: @client, sub: make_sub(@client), coach: @sara, new_start: 9.days.from_now.change(hour: 15, usec: 0))
    old = undone { trips { old_accept(request, @sara) }.size }
    assert_operator counts.first, :<, old
  end
  test "A4 review: a move into a session with no coach asks the owner to choose one (the old way never did)" do
    request = move_request(new_start: 5.days.from_now.change(usec: 0), coach: nil)
    OutboxMessage.delete_all
    new_accept(request, @owner)
    moved = Booking.find_by!(id: SessionReplacementRequest.find(request.id).new_booking_id)
    asked = OutboxMessage.where(kind: "notify").map(&:payload).select { _1["type"] == "session.needs_coach" }
    assert_equal [ [ @owner.id, moved.slot_id ] ], asked.map { [ _1.dig("to", "id"), _1.dig("refs", "slotId") ] }
  end

end
