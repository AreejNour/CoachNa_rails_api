require "test_helper"
require "support/notify_compare"
require "support/old_notify/training_chat"

# TEMPORARY (notification service, Task 14c; remove in Task 15). R18 "a place's staff wrote to a client" in the training chat
# (ProviderApp::TrainingChat), the old way (an in-app row and a push written by Rails, test/support/old_notify/training_chat.rb)
# against the new way (a `notify` row, Node's src/notify/catalog/chat.ts), both sent through the real Node workers with every
# outside sender captured. Any difference fails. Skipped unless NOTIFY_COMPARE is set: see test/support/notify_compare.rb.
class TrainingChatCompareTest < ActiveSupport::TestCase
  include NotifyCompare::TestCase

  # A send adds a message and moves the conversation's last_message_at.
  TOUCHES = %w[conversations messages].freeze
  JPEG = "\xFF\xD8\xFF\xE0\x00\x10JFIF".b

  # ---- building blocks, on the compare database (committed) ----

  def phone = "+2010#{rand(10**8).to_s.rjust(8, "0")}"

  def device(owner_type, owner_id, language)
    DeviceToken.create!(owner_type: owner_type, owner_id: owner_id, token: "ExponentPushToken[cmp-#{SecureRandom.uuid}]", platform: "android", language: language)
  end

  # A place (academy or private coach) with its owner, a client with an active package there (the chat is open), and their
  # conversation. `languages`: the client's phones.
  def make_chat(kind: "academy", name: nil, client_name: "Nour Ali", status: "active", languages: %w[ar])
    tag = SecureRandom.hex(3)
    place = Provider.create!(name: name || "Cmp chat #{kind} #{tag}", kind: kind, status: "approved")
    owner = GymUser.create!(provider: place, name: "Omar #{tag}", phone: phone, password_hash: "x", is_owner: true, coaches: true,
                            approval_status: "approved", status: "active")
    client = Client.create!(phone: phone, password_hash: "x", full_name: client_name, phone_verified_at: Time.current, status: status)
    languages.each { device("client", client.id, _1) }
    Subscription.create!(client: client, partner_type: "training", provider_id: place.id, status: "active", price_piastres: 100,
                         commission_percent: 0, commission_piastres: 0, starts_at: 1.day.ago, ends_at: 20.days.from_now, sessions_total: 8)
    Conversation.create!(kind: "training", client_id: client.id, provider_id: place.id)
    { place: place, owner: owner, client: client }
  end

  def chat(mode) = mode == :old ? ProviderApp::OldNotify::TrainingChat : ProviderApp::TrainingChat

  def photo = Rack::Test::UploadedFile.new(StringIO.new(JPEG), "image/jpeg", true, original_filename: "a.jpg")

  # Sends each item in order, `gap` seconds apart: a String is a text, :photo a photo.
  def say(mode, ctx, items, gap: 0)
    items.each_with_index do |item, i|
      sleep gap if i.positive? && gap.positive?
      place = Provider.find(ctx[:place].id)
      user = GymUser.find(ctx[:owner].id)
      if item == :photo
        chat(mode).send_photo!(user, place, ctx[:client].id, photo)
      else
        chat(mode).send_text!(user, place, ctx[:client].id, body: item)
      end
    end
  end

  def same!(name, items, expect:, gap: 0, &setup)
    assert_empty NotifyCompare.case!(name, setup: setup, touches: TOUCHES, expect: expect) { |mode, ctx| say(mode, ctx, items, gap: gap) }
  end

  # ---- fixed cases ----

  test "a text to an active client: one in-app row and a push per phone" do
    same!("chat_text", [ "Bring your goggles" ], expect: { inApp: 1, push: 2 }) { make_chat(languages: %w[ar en]) }
  end

  test "two messages 100 ms apart give one notice (the second folds into the unread first)" do
    same!("chat_two_messages", [ "Bring your goggles", "and a towel" ], gap: 0.1, expect: { inApp: 1, push: 1 }) { make_chat }
  end

  test "a suspended client: the in-app row only, and still one for two messages" do
    same!("chat_suspended", [ "hi" ], expect: { inApp: 1 }) { make_chat(status: "suspended", languages: %w[ar en]) }
    same!("chat_suspended_two", [ "hi", "again" ], gap: 0.1, expect: { inApp: 1 }) { make_chat(status: "suspended") }
  end

  test "a photo: صورة / Photo" do
    same!("chat_photo", [ :photo ], expect: { inApp: 1, push: 2 }) { make_chat(languages: %w[ar en]) }
  end

  test "a long message: the first 100 characters, an emoji counted as one" do
    same!("chat_long", [ "#{"😀" * 3}#{"a" * 150}" ], expect: { inApp: 1, push: 1 }) { make_chat(languages: %w[en]) }
  end

  test "an Arabic message from an academy with an Arabic name" do
    same!("chat_arabic", [ "أحضر نظارة السباحة غدًا، الحصة الساعة الخامسة مساءً 👍🏽" ], expect: { inApp: 1, push: 2 }) do
      make_chat(name: "أكاديمية السباحة #{SecureRandom.hex(2)}", languages: %w[ar en])
    end
  end

  test "a private coach, a client without phones: the in-app row" do
    same!("chat_trainer_no_phone", [ "See you at 5" ], expect: { inApp: 1 }) { make_chat(kind: "trainer", languages: []) }
  end

  # The one intended change (owner's decision, Task 14c): a message the client read before the notice went out now gives
  # nothing. Today the in-app row was written with the message, and the push went out even once it was read.
  test "a message the client already read: today a row and a push, now nothing" do
    # No `expect`: the new run sending nothing is the point. The old run must still have delivered (the harness checks).
    lines = NotifyCompare.run("chat_already_read", setup: -> { make_chat(languages: %w[ar en]) }, touches: TOUCHES) do |mode, ctx|
      say(mode, ctx, [ "Bring your goggles" ])
      # The client opens the chat (Node markTrainingChatRead): staff messages and the unread new_message row are read.
      conv = Conversation.training.find_by!(client_id: ctx[:client].id, provider_id: ctx[:place].id)
      Message.where(conversation_id: conv.id, sender_type: "staff", read_at: nil).update_all(read_at: Time.current)
      Notification.where(recipient_type: "client", recipient_id: ctx[:client].id, type: "new_message", read_at: nil)
                  .where("data->>'conversationId' = ?", conv.id).update_all(read_at: Time.current)
    end
    # Old: the row and a push to each of the 2 phones. New: none of them.
    assert_equal 3, lines.size, lines.join("\n")
    assert lines.all? { _1.end_with?("→ (none)") }, lines.join("\n")
    assert_equal 1, lines.count { _1.start_with?("inApp message:") }
    assert_equal 2, lines.count { _1.start_with?("push message:") }
  end

  # ---- random ----

  # The compare database is shared with other tasks' comparisons, and the harness takes every outbox row written in a case's
  # window. The old R18 path never writes a `notify` row, so an old run that has one picked up another run's row: the case is
  # run again with fresh data (at most 3 times) and said so. Any other error, and every difference, still fails.
  def with_retry(name)
    tries = 0
    begin
      yield
    rescue RuntimeError => e
      raise unless e.message.include?("no handler for outbox kind notify") && (tries += 1) < 3

      puts "[compare] #{name}: another run's notify row in the old run's window, running it again"
      retry
    end
  end

  test "30 random conversations" do
    rng = Random.new(20261224)
    letters = [ "a", "b", "Z", " ", "\n", "ح", "ص", "ة", "ً", "😀", "👍🏽", "1", ".", "<", "&" ]
    body = -> { "m" + Array.new(rng.rand(0..259)) { letters[rng.rand(letters.size)] }.join }
    totals = Hash.new(0)
    differences = 0
    30.times do |i|
      status = %w[active active active suspended deactivated][rng.rand(5)]
      languages = Array.new(rng.rand(0..2)) { %w[ar en][rng.rand(2)] }
      kind = %w[academy trainer][rng.rand(2)]
      items = Array.new(rng.rand(1..3)) { rng.rand < 0.2 ? :photo : body.call }
      gap = items.size > 1 ? 0.05 : 0
      lines = with_retry("chat_random_#{i}") do
        NotifyCompare.run("chat_random_#{i}", setup: -> { make_chat(kind: kind, status: status, languages: languages) },
                          touches: TOUCHES, expect: { inApp: 1 }) { |mode, ctx| say(mode, ctx, items, gap: gap) }
      end
      differences += lines.size
      puts lines if lines.any?
      totals[:messages] += items.size
      totals[:pushed] += 1 if status == "active" && languages.any?
    end
    puts "[compare] R18 training chat, 30 random: #{differences} difference(s); #{totals[:messages]} messages, #{totals[:pushed]} cases with a push"
    assert totals[:pushed].positive?
    assert_equal 0, differences
  end
end
