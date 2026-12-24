require "test_helper"

# Chats with academies and private coaches (milestone 7c, owner decisions 2026-12-24): the list, latest first, 50 a page,
# and each chat read only, with every open recorded.
class Admin::TrainingChatsTest < ActionDispatch::IntegrationTest
  setup do
    @admin = AdminUser.create!(email: "chats@coachna.app", name: "Chats", password: "Secret123")
    post "/admin/login", params: { email: "chats@coachna.app", password: "Secret123" }
    @place = Provider.create!(name: "Nile Swim", kind: "academy", status: "approved")
  end

  @@seq = 0
  def chat(messages: 1, at: Time.current, name: nil)
    @@seq += 1
    client = Client.create!(full_name: name || "Client #{@@seq}", phone: format("+20162%07d", @@seq), password_hash: "h")
    conv = Conversation.create!(kind: "training", client: client, provider: @place, last_message_at: (at if messages.positive?))
    messages.times { |i| Message.create!(conversation: conv, sender_type: i.even? ? "client" : "staff", sender_id: client.id, body: "Hello #{i}", sent_at: at - (messages - i).minutes) }
    conv
  end

  test "the menu's Chats opens the list, latest first, 50 a page, chats with messages only" do
    51.times { |i| chat(at: Time.current - i.hours) }
    chat(messages: 0, name: "Silent Sam")
    get "/admin"
    assert_select "nav.side a[href='/admin/provider-chats']", /Chats/
    get "/admin/provider-chats"
    assert_select "tbody tr.clickable", 50
    assert_select ".pager a", text: /Next/
    assert_select "td .name", text: "Silent Sam", count: 0
  end

  test "each row shows the place, the last message and how many there are" do
    c = chat(messages: 3, name: "Sara Mohamed")
    get "/admin/provider-chats"
    assert_select "tr[data-href=?] td", "/admin/provider-chats/#{c.id}", /Hello 2/
    assert_select "tr[data-href=?] td.count", "/admin/provider-chats/#{c.id}", "3"
  end

  test "a chat shows its messages oldest first and records who opened it" do
    c = chat(messages: 2, name: "Sara Mohamed")
    assert_difference -> { AdminChatView.where(conversation_id: c.id, admin_id: @admin.id).count }, 1 do
      get "/admin/provider-chats/#{c.id}"
    end
    assert_response :ok
    assert_select "h1", /Sara Mohamed/
    bodies = css_select(".chat-msg .chat-text").map { _1.text.strip }
    assert_equal [ "Hello 0", "Hello 1" ], bodies
    assert_select ".chat-views", /Chats/
  end

  test "a chat that is not with an academy or private coach is not found here" do
    get "/admin/provider-chats/00000000-0000-0000-0000-000000000000"
    assert_response :not_found
  end
end
