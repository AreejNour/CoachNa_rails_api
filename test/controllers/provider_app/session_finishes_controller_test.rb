require "test_helper"
require "support/finish_session"

# POST /provider/sessions/:slot_id/finish
class ProviderApp::SessionFinishesControllerTest < ActionDispatch::IntegrationTest
  include FinishSession

  setup do
    make_started
    @slot.update!(kind: "group")
    seat
  end

  def post_finish(user, slot: @slot)
    post "/provider/sessions/#{slot.id}/finish", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(user.id)}" }, as: :json
  end

  test "an academy coach finishes their own session; the answer is the session, finished" do
    post_finish(@sara)
    assert_response :ok
    data = response.parsed_body["data"]
    assert_equal [ @slot.id, true, "coach", 1 ], [ data.dig("session", "slotId"), data.dig("session", "finished"), data.dig("session", "finishedBy"), data["notified"] ]
    assert_not_nil data.dig("session", "finishedAt")
  end

  test "another academy coach gets 403, a wrong id 404, a session ahead 409" do
    post_finish(@omar)
    assert_response :forbidden
    post "/provider/sessions/nope/finish", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }, as: :json
    assert_response :not_found
    post_finish(@owner, slot: session(coach: @sara, at: 1.hour.from_now))
    assert_response :conflict
    assert_nil @slot.reload.finished_at
  end

  test "the owner finishes it; the list and history show it finished" do
    post_finish(@owner)
    assert_response :ok
    get "/provider/sessions/history", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }
    row = response.parsed_body.dig("data", "sessions").find { _1["slotId"] == @slot.id }
    assert_equal [ true, "owner" ], row.values_at("finished", "finishedBy")
  end
end
