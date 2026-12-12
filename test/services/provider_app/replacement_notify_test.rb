require "test_helper"
require_relative "../../support/replacement_fixtures"

class ProviderApp::ReplacementNotifyTest < ActiveSupport::TestCase
  include ReplacementFixtures

  setup do
    build_academy
    @client = make_client
    @sub = make_sub(@client)
  end

  def to_ids = staff_pushes.map { _1.payload.dig("recipient", "id") }.sort

  test "a staff proposal's outcome reaches the slot's coach and the requesting user" do
    # requester is the owner, the session is Sara's
    req = make_request(client: @client, sub: @sub, by: "staff", coach: @sara)
    req.update!(requested_by_id: @owner.id)
    %w[accepted declined expired].each do |event|
      OutboxMessage.where(kind: "push").delete_all
      ProviderApp::ReplacementNotify.call(event, req)
      assert_equal [ @owner.id, @sara.id ].sort, to_ids, event
    end
  end

  test "the requester is not told twice, and a removed requester is skipped" do
    req = make_request(client: @client, sub: @sub, by: "staff", coach: @sara)
    req.update!(requested_by_id: @sara.id)
    ProviderApp::ReplacementNotify.call("accepted", req)
    assert_equal [ @sara.id ], to_ids

    OutboxMessage.where(kind: "push").delete_all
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
end
