require "test_helper"
require_relative "../../support/replacement_fixtures"

class ProviderApp::ReplacementNotifyTest < ActiveSupport::TestCase
  include ReplacementFixtures

  setup do
    build_academy
    @client = make_client
    @sub = make_sub(@client)
  end

  def to_ids = staff_pushes.map { _1.dig("to", "id") }.sort

  test "a staff proposal's outcome reaches the slot's coach and the requesting user" do
    # requester is the owner, the session is Sara's
    req = make_request(client: @client, sub: @sub, by: "staff", coach: @sara)
    req.update!(requested_by_id: @owner.id)
    %w[accepted declined expired].each do |event|
      OutboxMessage.where(kind: "notify").delete_all
      ProviderApp::ReplacementNotify.call(event, req)
      assert_equal [ @owner.id, @sara.id ].sort, to_ids, event
    end
  end

  test "the requester is not told twice, and a removed requester is skipped" do
    req = make_request(client: @client, sub: @sub, by: "staff", coach: @sara)
    req.update!(requested_by_id: @sara.id)
    ProviderApp::ReplacementNotify.call("accepted", req)
    assert_equal [ @sara.id ], to_ids

    OutboxMessage.where(kind: "notify").delete_all
    req.update!(requested_by_id: @lina.id)
    @lina.update!(status: "removed")
    ProviderApp::ReplacementNotify.call("accepted", req)
    assert_equal [ @sara.id ], to_ids
  end

  test "a client request's expiry still tells only the slot's coach" do
    req = make_request(client: @client, sub: @sub, by: "client", coach: @sara)
    ProviderApp::ReplacementNotify.call("expired", req)
    assert_equal [ @sara.id ], to_ids
  end

  test "the requests: type, channels, refs and the facts the words need, never the client's note" do
    req = make_request(client: @client, sub: @sub, by: "staff", coach: @sara, note: "Doctor at 5")
    req.booking.slot.update!(cancel_reason: "Coach is sick")
    settlement = { type: "package", left: 6, total: 8 }
    old = req.booking.slot.starts_at.utc.iso8601(3)
    asked = ProviderApp::ReplacementNotify.requests("withdrawn", req, settlement: settlement)
    refs = { requestId: req.id }
    given = { type: "package", left: 6, total: 8 }
    assert_equal [
      { type: "replacement.withdrawn.client", channels: %w[in_app push], to: { type: "client", id: @client.id }, refs: refs,
        facts: { clock: "rails", oldStartsAt: old, outcome: given } },
      { type: "replacement.session_cancelled.client", channels: %w[email], to: { type: "client", id: @client.id }, refs: refs,
        facts: { clock: "rails", oldStartsAt: old, reason: "Coach is sick", outcome: given } }
    ], asked
    asked.each { Notify.check!(_1) }

    staff = ProviderApp::ReplacementNotify.requests("expired", req)
    assert_equal [ [ "replacement.expired.staff", { clock: "rails", oldStartsAt: old, coachId: @sara.id } ], [ "replacement.expired.client", { clock: "rails", oldStartsAt: old } ],
                   [ "replacement.session_cancelled.client", { clock: "rails", oldStartsAt: old, reason: "Coach is sick" } ] ],
                 staff.map { _1.values_at(:type, :facts) }
    accepted = ProviderApp::ReplacementNotify.requests("accepted", req)
    assert_equal [ { clock: "rails", coachId: @sara.id } ], accepted.map { _1[:facts] }.uniq # an acceptance states no old time
    assert_not_includes (asked + staff + accepted).to_json, "Doctor at 5"
  end

  test "no email without an address" do
    @client.update!(email: nil)
    req = make_request(client: @client, sub: @sub, by: "staff", coach: @sara)
    assert_equal [ "replacement.declined.staff" ], ProviderApp::ReplacementNotify.requests("declined", req).map { _1[:type] }.uniq
    assert_equal [ "replacement.withdrawn.client" ], ProviderApp::ReplacementNotify.requests("withdrawn", req).map { _1[:type] }
  end
end
