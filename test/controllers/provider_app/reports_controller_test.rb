require "test_helper"

# Staff report a client's message or a review, and block the chat with a client.
class ProviderApp::ReportsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @academy = give_sports(Provider.create!(name: "Swim Academy", kind: "academy", status: "approved"), "swimming")
    @branch = Branch.create!(provider: @academy, name: "Main", status: "active")
    @owner = staff("Omar Owner", 1, is_owner: true)
    @sara = staff("Sara Coach", 2)
    @hany = staff("Hany Coach", 3)
    @nour = Client.create!(phone: "+201088810001", password_hash: "h", full_name: "Nour Ali")
    book(@nour, @sara)
    @chat = Conversation.create!(kind: "training", client_id: @nour.id, provider_id: @academy.id, last_message_at: Time.current)
    @said = say("client", @nour.id, "Nasty words")
    @answer = say("staff", @sara.id, "Please stop")
  end

  def staff(name, number, is_owner: false, provider: @academy)
    GymUser.create!(provider: provider, name: name, phone: "+20101237100#{number}", password_hash: "h", is_owner: is_owner, status: "active")
  end

  def book(client, coach)
    at = 2.days.from_now
    slot = SessionSlot.create!(sport_id: sport_id("swimming"), provider: @academy, branch: @branch, coach_id: coach.id, kind: "private", starts_at: at, ends_at: at + 1.hour, capacity: 1, status: "open")
    sub = Subscription.create!(client_id: client.id, partner_type: "training", provider_id: @academy.id, status: "active", price_piastres: 100, commission_percent: 10,
                               commission_piastres: 10, starts_at: Time.current, ends_at: at + 1.hour, sessions_total: 1)
    @booking = Booking.create!(client: client, slot: slot, provider: @academy, subscription_id: sub.id, party_size: 1, status: "booked")
  end

  def say(type, id, text) = Message.create!(conversation_id: @chat.id, sender_type: type, sender_id: id, body: text, sent_at: Time.current)
  def auth(user) = { "Authorization" => "Bearer #{ProviderApp::AccessToken.sign(user.id)}" }
  def data = response.parsed_body["data"]
  def error = response.parsed_body["error"]

  def report(user, id, type: "message", reason: "rude", **more)
    post "/provider/reports", params: { type: type, id: id, reason: reason, **more }, headers: auth(user), as: :json
    response.status
  end

  def review(client = @nour, **more) = TrainingReview.create!(client_id: client.id, provider_id: @academy.id, rating: 1, body: "Awful", status: "visible", tags: [], **more)

  test "a reported message is kept once per person, with who and why" do
    assert_equal 201, report(@sara, @said.id, details: " insulted me ")
    assert_equal 201, report(@sara, @said.id, reason: "spam")
    assert_equal 201, report(@owner, @said.id)
    assert_equal 2, ContentReport.count
    kept = ContentReport.find_by!(reporter_id: @sara.id)
    assert_equal [ "message", @said.id, "staff", @academy.id, @nour.id, "rude", "insulted me", "open" ],
                 kept.values_at(:target_type, :target_id, :reporter_type, :provider_id, :client_id, :reason, :details, :status)
  end

  test "a review is reported by the owner only" do
    bad = review
    assert_equal 201, report(@owner, bad.id, type: "review", reason: "other")
    assert_equal 404, report(@sara, bad.id, type: "review")
    bad.update!(status: "hidden")
    assert_equal 404, report(@owner, bad.id, type: "review")
  end

  test "refused: a colleague's message, a chat not theirs, another place, bad input" do
    assert_equal 409, report(@owner, @answer.id)
    assert_equal 404, report(@hany, @said.id)
    other = Provider.create!(name: "Other", kind: "academy", status: "approved")
    assert_equal 404, report(staff("Else", 4, is_owner: true, provider: other), @said.id)
    assert_equal [ 400, 400, 400, 400 ], [ report(@owner, "x"), report(@owner, @said.id, reason: "x"), report(@owner, @said.id, type: "x"), report(@owner, @said.id, details: "x" * 501) ]
    assert_equal 0, ContentReport.count
  end

  test "a block stops the messages both ways and leaves the booking; the place lifts its own" do
    post "/provider/chats/#{@nour.id}/block", headers: auth(@sara)
    assert_equal({ "blocked" => true }, data)
    assert_equal @sara.id, @chat.reload.blocked_by_staff_id

    post "/provider/chats/#{@nour.id}/messages", params: { body: "Hello" }, headers: auth(@owner), as: :json
    assert_equal [ 409, "chat blocked" ], [ response.status, error ]
    get "/provider/chats/#{@nour.id}/messages", headers: auth(@owner)
    assert_equal [ false, "us", 2 ], [ data["open"], data["blocked"], data["messages"].size ]
    get "/provider/chats", headers: auth(@owner)
    assert_equal [ false, "us" ], data["chats"].sole.values_at("open", "blocked")
    assert_equal "booked", @booking.reload.status

    delete "/provider/chats/#{@nour.id}/block", headers: auth(@owner)
    post "/provider/chats/#{@nour.id}/messages", params: { body: "Hello" }, headers: auth(@owner), as: :json
    assert_response :created
  end

  test "a client's block can't be lifted by the place, and a coach who doesn't see the chat can't block it" do
    @chat.update!(blocked_by_client_at: Time.current)
    delete "/provider/chats/#{@nour.id}/block", headers: auth(@owner)
    get "/provider/chats/#{@nour.id}/messages", headers: auth(@owner)
    assert_equal [ false, "them" ], data.values_at("open", "blocked")
    post "/provider/chats/#{@nour.id}/block", headers: auth(@hany)
    assert_response :not_found
  end

  test "a hidden message has no text and no photo" do
    @said.update!(hidden_at: Time.current, attachment_key: "chat/x.jpg", attachment_mime: "image/jpeg")
    get "/provider/chats/#{@nour.id}/messages", headers: auth(@sara)
    assert_equal [ nil, nil, true ], data["messages"].first.values_at("body", "photoUrl", "hidden")
    get "/provider/chats/#{@nour.id}/messages/#{@said.id}/photo", headers: auth(@sara)
    assert_response :not_found
    assert_equal 404, report(@sara, @said.id)
  end

  test "a message with a clear insult is refused" do
    post "/provider/chats/#{@nour.id}/messages", params: { body: "يا ابن الكَلب" }, headers: auth(@owner), as: :json
    assert_equal [ 422, "rude words" ], [ response.status, error ]
    assert_equal 2, @chat.messages.count
  end
end
