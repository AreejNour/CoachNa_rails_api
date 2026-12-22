require "test_helper"
require "support/trips"

class NotifyTest < ActiveSupport::TestCase
  include Trips

  UUID = "11111111-1111-4111-8111-111111111111"
  setup do
    Notify.contract = Rails.root.join("test/fixtures/files/notification_types_test.json").to_s
    CoachApp::QueuePublisher.adapter = CoachApp::QueuePublisher::TestAdapter.new
  end
  teardown do
    Notify.contract = nil
    CoachApp::QueuePublisher.adapter = nil
  end

  def publisher = CoachApp::QueuePublisher.adapter

  def facts(**over) = { name: "abc", count: 3, price: 1.5, paid: true, startsAt: "2026-12-22T10:00:00Z", kind: "a",
                        who: { age: 4 }, tags: [ "x", "yy" ] }.merge(over)

  def request(**over) = { type: "test_all", channels: [ "push" ], to: { type: "client", id: UUID },
                          refs: { sessionId: UUID }, facts: facts }.merge(over)

  test "call! writes one notify row with camelCase payload and publishes after the commit" do
    id = nil
    OutboxMessage.transaction do
      id = Notify.call!(**request)
      assert_empty publisher.published
    end
    row = OutboxMessage.find(id)
    assert_equal "notify", row.kind
    assert_equal [ 1, "test_all", [ "push" ], { "type" => "client", "id" => UUID }, { "sessionId" => UUID } ],
                 row.payload.values_at("v", "type", "channels", "to", "refs")
    assert_equal "a", row.payload["facts"]["kind"]
    assert_equal 1, publisher.published.size
    assert_not_nil row.reload.published_at
  end

  test "call! writes and publishes nothing on a rollback" do
    OutboxMessage.transaction do
      Notify.call!(**request)
      raise ActiveRecord::Rollback
    end
    assert_equal 0, OutboxMessage.count
    assert_empty publisher.published
  end

  test "many! sends one insert for a hundred and keeps order" do
    sent = trips { OutboxMessage.transaction { @ids = Notify.many!(Array.new(100) { request }) } }
    assert_equal 1, sent.count { _1.match?(/INSERT INTO "outbox_messages"/) }
    assert_equal 1, sent.count { _1.match?(/SELECT now\(\)/) }
    assert_equal 100, publisher.published.size
    assert_equal @ids, OutboxMessage.order(:created_at).ids
    assert_equal 100, OutboxMessage.distinct.count(:created_at)
  end

  test "many! with nothing does nothing" do
    assert_equal [], trips { assert_equal [], Notify.many!([]) }
  end

  test "row gives the same payload as call!" do
    row = Notify.row(**request, at: Time.current)
    id = Notify.call!(**request)
    assert_equal OutboxMessage.find(id).payload, JSON.parse(row[:payload].to_json)
    assert_equal %i[id kind payload created_at], row.keys
  end

  test "keys are passed as the contract names them, with no conversion" do
    assert_raises(Notify::Invalid) { Notify.check!(request(refs: { session_id: UUID })) }
    assert_raises(Notify::Invalid) { Notify.check!(request(facts: facts.except(:startsAt).merge(starts_at: "2026-12-22T10:00:00Z"))) }
  end

  test "an optional ref and fact may be left out or given" do
    assert_nothing_raised { Notify.check!(request(refs: { sessionId: UUID, branchId: UUID }, facts: facts(note: "n"))) }
  end

  test "Invalid for the request" do
    [ request(type: "nope"), request(channels: []), request(channels: [ "sms" ]), request(channels: %w[push push]),
      request(to: { type: "admin", id: UUID }), request(to: { type: "client", id: "x" }),
      request(refs: {}), request(refs: { sessionId: "nope" }), request(refs: { sessionId: UUID, other: UUID }) ].each do |bad|
      assert_raises(Notify::Invalid, bad.inspect) { Notify.check!(bad) }
    end
  end

  test "Invalid for the facts" do
    [ facts.except(:count), facts.merge(extra: 1), facts(count: "3"), facts(count: 3.5), facts(price: "1"), facts(paid: "yes"),
      facts(startsAt: "yesterday"), facts(kind: "c"), facts(name: ""), facts(name: "toolong"), facts(name: 5),
      facts(who: { age: "4" }), facts(who: {}), facts(who: { age: 4, x: 1 }), facts(who: "no"),
      facts(tags: []), facts(tags: %w[a b c]), facts(tags: [ "long" ]), facts(tags: "a") ].each do |bad|
      assert_raises(Notify::Invalid, bad.inspect) { Notify.check!(request(facts: bad)) }
    end
  end

  test "from: allowed type passes and is sent; wrong type, wrong shape, or a type without from are refused" do
    id = Notify.call!(**request(from: { type: "provider", id: UUID }))
    assert_equal({ "type" => "provider", "id" => UUID }, OutboxMessage.find(id).payload["from"])
    [ { type: "client", id: UUID }, { type: "provider", id: "x" }, { type: "provider", id: UUID, extra: 1 }, { type: "provider" }, "p" ].each do |bad|
      assert_raises(Notify::Invalid, bad.inspect) { Notify.check!(request(from: bad)) }
    end
    assert_raises(Notify::Invalid) { Notify.check!(request(type: "test_small", facts: {}, from: { type: "provider", id: UUID })) }
  end

  test "to must have exactly type and id" do
    assert_raises(Notify::Invalid) { Notify.check!(request(to: { type: "client", id: UUID, extra: 1 })) }
    assert_raises(Notify::Invalid) { Notify.check!(request(to: { type: "client" })) }
  end

  test "iso_time is UTC Z only and a real time" do
    assert_nothing_raised { Notify.check!(request(facts: facts(startsAt: "2026-12-22T10:00:00.123Z"))) }
    [ "2026-12-22T10:00:00+02:00", "2026-12-22T10:00Z", "2026-13-45T25:61:00Z", "2026-02-30T10:00:00Z" ].each do |bad|
      assert_raises(Notify::Invalid, bad) { Notify.check!(request(facts: facts(startsAt: bad))) }
    end
  end

  test "string length counts UTF-16 units, as zod does" do
    assert_nothing_raised { Notify.check!(request(facts: facts(name: "ab\u{1F600}"))) } # 4 units
    assert_raises(Notify::Invalid) { Notify.check!(request(facts: facts(name: "\u{1F600}\u{1F600}\u{1F600}"))) } # 6 units
  end

  test "number takes Integer and finite Float only" do
    [ 2, 2.5 ].each { |ok| assert_nothing_raised { Notify.check!(request(facts: facts(price: ok))) } }
    [ BigDecimal("1.5"), Rational(1, 2), Float::NAN, Float::INFINITY ].each do |bad|
      assert_raises(Notify::Invalid, bad.to_s) { Notify.check!(request(facts: facts(price: bad))) }
    end
  end

  test "string-keyed requests are accepted like symbol-keyed ones" do
    string_keyed = JSON.parse(request.to_json)
    assert_nothing_raised { Notify.check!(string_keyed) }
    assert_raises(Notify::Invalid) { Notify.check!(string_keyed.merge("type" => "nope")) }
  end

  test "call! raises Invalid and writes nothing" do
    assert_raises(Notify::Invalid) { Notify.call!(**request(type: "nope")) }
    assert_equal 0, OutboxMessage.count
  end

  test "the shipped contract loads" do
    Notify.contract = nil
    assert_kind_of Hash, Notify.contract
  end
end
