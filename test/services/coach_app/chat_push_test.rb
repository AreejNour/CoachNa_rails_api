require "test_helper"

class CoachApp::ChatPushTest < ActiveSupport::TestCase
  JPEG = ("\xFF\xD8\xFF".b + "x" * 20).freeze

  setup do
    @coach = Coach.create!(phone: "+201012349001", password_hash: "h", full_name: "Coach Mona")
    @client = Client.create!(phone: "+201012349101", password_hash: "h", full_name: "Cl", status: "active")
    pkg = @coach.coach_packages.create!(name: "P", price_piastres: 1000, duration_days: 30, includes: [ "x" ])
    now = Time.current
    @sub = Subscription.create!(client_id: @client.id, coach_id: @coach.id, package_id: pkg.id, status: "active",
                                price_piastres: 1000, commission_percent: 10, commission_piastres: 100,
                                starts_at: now - 1.day, ends_at: now + 30.days)
    @conv = Conversation.create!(subscription_id: @sub.id, last_message_at: now)
  end

  def pushes = OutboxMessage.where(kind: "push")

  def photo
    f = Tempfile.new([ "secret-name", ".jpg" ])
    f.binmode
    f.write(JPEG)
    f.rewind
    Rack::Test::UploadedFile.new(f.path, "image/jpeg")
  end

  test "text message enqueues one push with the exact payload" do
    CoachApp::Chat.send_text!(@coach, @conv.id, body: "x" * 150)

    assert_equal 1, pushes.count
    p = pushes.first.payload
    row = Notification.find_by!(recipient_type: "client", recipient_id: @client.id, type: "new_message")
    assert_equal({ "type" => "client", "id" => @client.id }, p["recipient"])
    assert_equal row.id, p["notificationId"]
    assert_equal({ "ar" => "Coach Mona", "en" => "Coach Mona" }, p["title"])
    assert_equal({ "ar" => "x" * 100, "en" => "x" * 100 }, p["body"])
    assert_equal({ "screen" => "chat", "conversationId" => @conv.id, "subscriptionId" => @sub.id }, p["data"])
  end

  test "photo message pushes the photo label, never a file name" do
    CoachApp::Chat.send_photo!(@coach, @conv.id, photo)

    p = pushes.first.payload
    assert_equal({ "ar" => "📷 صورة", "en" => "📷 Photo" }, p["body"])
    assert_no_match(/secret|jpg|chat\//, p.to_json)
  end

  test "a burst pushes once; after the notification is read the next message pushes again" do
    3.times { |i| CoachApp::Chat.send_text!(@coach, @conv.id, body: "m#{i}") }
    assert_equal 1, pushes.count

    # The client's read path lives only in the Node API, so simulate it directly here.
    Notification.where(recipient_type: "client", recipient_id: @client.id).update_all(read_at: Time.current)
    CoachApp::Chat.send_text!(@coach, @conv.id, body: "again")
    assert_equal 2, pushes.count
  end

  test "a suspended client gets the in-app row but no push" do
    @client.update!(status: "suspended")
    CoachApp::Chat.send_text!(@coach, @conv.id, body: "hi")

    assert_equal 1, Notification.where(recipient_type: "client", recipient_id: @client.id).count
    assert_equal 0, pushes.count
  end

  test "a rolled-back send leaves no push" do
    assert_raises(RuntimeError) do
      Conversation.transaction do
        CoachApp::Chat.send_text!(@coach, @conv.id, body: "hi")
        raise "boom"
      end
    end
    assert_equal 0, pushes.count
    assert_equal 0, Notification.where(recipient_type: "client", recipient_id: @client.id).count
  end

  test "mark_read! clears the coach's new_message row for that conversation only, and the unread count" do
    other_client = Client.create!(phone: "+201012349102", password_hash: "h", full_name: "O", status: "active")
    pkg = @coach.coach_packages.first
    other_sub = Subscription.create!(client_id: other_client.id, coach_id: @coach.id, package_id: pkg.id, status: "active",
                                     price_piastres: 1000, commission_percent: 10, commission_piastres: 100,
                                     starts_at: 1.day.ago, ends_at: 30.days.from_now)
    other = Conversation.create!(subscription_id: other_sub.id, last_message_at: Time.current)
    [ @conv, other ].each do |c|
      Notification.create!(recipient_type: "coach", recipient_id: @coach.id, type: "new_message", title: "t", body: "b",
                           data: { "conversationId" => c.id })
    end
    assert_equal 2, CoachApp::Notifications.unread_count(@coach)

    CoachApp::Chat.mark_read!(@coach, @conv.id)

    assert_equal 1, CoachApp::Notifications.unread_count(@coach)
    unread = Notification.where(recipient_type: "coach", recipient_id: @coach.id, type: "new_message", read_at: nil)
    assert_equal [ other.id ], unread.map { |n| n.data["conversationId"] }
  end
end
