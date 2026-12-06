require "test_helper"

class CoachApp::OutboxPushTest < ActiveSupport::TestCase
  setup do
    CoachApp::QueuePublisher.adapter = CoachApp::QueuePublisher::TestAdapter.new
    @coach = Coach.create!(phone: "+201012340001", password_hash: "h", full_name: "Coach")
  end
  teardown { CoachApp::QueuePublisher.adapter = nil }

  def payload(recipient)
    { recipient: recipient, title: { "ar" => "عنوان", "en" => "Title" }, body: { "ar" => "نص", "en" => "Body" },
      data: { screen: "coach_home" } }
  end

  test "push! writes outbox and notification rows with both languages" do
    id = CoachApp::Outbox.push!(payload: payload({ type: "coach", id: @coach.id }), type: "coach_status")

    note = Notification.find_by!(recipient_type: "coach", recipient_id: @coach.id)
    assert_equal [ "coach_status", "عنوان", "Title", "نص", "Body", { "screen" => "coach_home" } ],
                 [ note.type, note.title, note.title_en, note.body, note.body_en, note.data ]
    row = OutboxMessage.find(id)
    assert_equal "push", row.kind
    assert_equal note.id, row.payload["notificationId"]
    assert_equal 1, CoachApp::QueuePublisher.adapter.published.size
  end

  test "push! leaves neither row when the outbox insert fails" do
    swap_method(CoachApp::Outbox, :enqueue!, ->(**) { raise "boom" }) do
      assert_raises(RuntimeError) do
        CoachApp::Outbox.push!(payload: payload({ type: "coach", id: @coach.id }), type: "coach_status")
      end
    end
    assert_equal 0, Notification.count
    assert_equal 0, OutboxMessage.count
  end

  test "push! skips the row for other recipients" do
    id = CoachApp::Outbox.push!(payload: payload({ type: "admin", id: SecureRandom.uuid }), type: "coach_status")

    assert_equal 0, Notification.count
    assert_nil OutboxMessage.find(id).payload["notificationId"]
  end
end
