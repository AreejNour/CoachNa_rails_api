require "test_helper"
require "support/weekly_times"

# A client who deleted their account from the client app (the Node API, coaches_api/src/client/delete-account.writer.ts): what
# their coaches and the admin still see. The row is written here as Node leaves it.
class DeletedClientTest < ActionDispatch::IntegrationTest
  include WeeklyTimes

  NAME = "عميل CoachNa".freeze

  setup do
    make_place
    @client.update!(full_name: "Nour Hassan", email: "nour@example.com")
    @phone = @client.phone
    @child = ClientChild.create!(client_id: @client.id, first_name: "Youssef", date_of_birth: "2016-05-14", gender: "male", allergies: %w[nuts], coach_note: "Shy")
    @sub.update!(sessions_total: 8, sessions_used: 1)
    @past = session(at: 1.day.ago)
    book(@past).update_columns(child_id: @child.id, attendance: "attended")
    @chat = Conversation.create!(kind: "training", client_id: @client.id, provider_id: @provider.id, last_message_at: 1.hour.ago)
    Message.create!(conversation_id: @chat.id, sender_type: "client", sender_id: @client.id, body: "See you", sent_at: 1.hour.ago)
  end

  def delete_client
    @client.update_columns(full_name: NAME, phone: "deleted-#{@client.id}", email: nil, status: "deactivated", deleted_at: Time.current, password_hash: "!")
    @child.update_columns(first_name: "طفل", date_of_birth: "2016-01-01", allergies: nil, coach_note: nil, deleted_at: Time.current)
    @sub.update_columns(status: "cancelled")
  end

  def coach(verb, path, **) = public_send(verb, "/provider/#{path}", headers: { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(@owner.id)}" }, as: :json, **)
  def sign_in_admin
    AdminUser.create!(email: "team@coachna.app", name: "Team", password: "Secret123")
    post "/admin/login", params: { email: "team@coachna.app", password: "Secret123" }
  end

  def assert_nothing_private
    [ "Nour", "Hassan", "nour@example.com", @phone, "Youssef", "nuts", "Shy" ].each { assert_not_includes response.body, _1 }
  end

  test "the coach still has the session and the chat, without who it was" do
    delete_client
    paths = [ "chats", "chats/#{@client.id}/messages", "sessions/history", "sessions/#{@past.id}" ]
    paths.each do |path|
      coach(:get, path)
      assert_response :ok, path
      assert_nothing_private
    end
    coach(:get, "chats/#{@client.id}/messages")
    assert_includes response.body, "See you"
  end

  test "the chat closes at once: a coach can't write to nobody" do
    coach(:post, "chats/#{@client.id}/messages", params: { body: "Hello" })
    assert_response :success
    delete_client
    coach(:post, "chats/#{@client.id}/messages", params: { body: "Hello?" })
    assert_response :conflict
    coach(:get, "chats")
    assert_equal false, response.parsed_body.dig("data", "chats").find { _1["clientId"] == @client.id }["open"]
  end

  test "the admin reads that the client deleted it, with nothing to press and no name" do
    delete_client
    sign_in_admin
    [ "/admin/clients", "/admin/clients/#{@client.id}" ].each do |path|
      get path
      assert_response :ok
      assert_includes response.body, "Deleted by the client"
      assert_nothing_private
      assert_not_includes response.body, "/admin/clients/#{@client.id}/reactivate"
    end
    get "/admin/promo_codes/new", params: { search_clients: "1", promo_code: { client_q: "CoachNa" } }
    assert_not_includes response.body, @client.id
  end

  test "a client the admin deactivated is still said to be deactivated" do
    @client.update_columns(status: "deactivated")
    sign_in_admin
    get "/admin/clients/#{@client.id}"
    assert_not_includes response.body, "Deleted by the client"
  end

  test "the filter for sessions shows that a client left" do
    Notification.create!(recipient_type: "provider", recipient_id: @owner.id, type: "client_left", title: "أحد العملاء حذف حسابه", title_en: "A client deleted their account", body: "x", body_en: "x", data: {})
    coach(:get, "notifications?about=sessions")
    assert_includes response.body, "client_left"
  end
end
