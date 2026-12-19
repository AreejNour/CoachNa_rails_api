require "test_helper"
require "support/trips"

class CoachApp::OutboxTest < ActiveSupport::TestCase
  include Trips

  setup { CoachApp::QueuePublisher.adapter = CoachApp::QueuePublisher::TestAdapter.new }
  teardown { CoachApp::QueuePublisher.adapter = nil }

  def publisher = CoachApp::QueuePublisher.adapter

  test "enqueue inside a rolled-back transaction leaves no row" do
    ActiveRecord::Base.transaction do
      CoachApp::Outbox.enqueue!(kind: "push", payload: { a: 1 })
      raise ActiveRecord::Rollback
    end

    assert_equal 0, OutboxMessage.count
  end

  test "enqueue returns the id of an unpublished row" do
    id = CoachApp::Outbox.enqueue!(kind: "email", payload: { to: "a@b.co" })

    row = OutboxMessage.find(id)
    assert_equal "email", row.kind
    assert_equal({ "to" => "a@b.co" }, row.payload)
    assert_nil row.published_at
    assert_empty publisher.published
  end

  test "publish_after_commit publishes the id on the kind's routing key and stamps the row" do
    push = CoachApp::Outbox.enqueue!(kind: "push", payload: {})
    email = CoachApp::Outbox.enqueue!(kind: "email", payload: {})

    CoachApp::Outbox.publish_after_commit([ push, email ])

    assert_equal [
      { exchange: "coachna", routing_key: "push", body: { outboxId: push }.to_json },
      { exchange: "coachna", routing_key: "email", body: { outboxId: email }.to_json }
    ].sort_by { |m| m[:routing_key] }, publisher.published.sort_by { |m| m[:routing_key] }
    assert_not_nil OutboxMessage.find(push).published_at
    assert_not_nil OutboxMessage.find(email).published_at
  end

  test "a raising publisher leaves the row unpublished and does not raise" do
    publisher.fail_with = RuntimeError.new("broker down")
    id = CoachApp::Outbox.enqueue!(kind: "push", payload: {})

    assert_nothing_raised { CoachApp::Outbox.publish_after_commit([ id ]) }
    assert_nil OutboxMessage.find(id).published_at
  end

  test "one failed publish does not stop the others" do
    first = CoachApp::Outbox.enqueue!(kind: "push", payload: {})
    second = CoachApp::Outbox.enqueue!(kind: "push", payload: {})
    publisher.fail_with = RuntimeError.new("down")
    publisher.fail_times = 1

    CoachApp::Outbox.publish_after_commit([ first, second ])

    assert_equal 1, OutboxMessage.where(id: [ first, second ], published_at: nil).count
    assert_equal 1, publisher.published.size
  end

  test "an unknown or empty id list is ignored" do
    assert_nothing_raised do
      CoachApp::Outbox.publish_after_commit([])
      CoachApp::Outbox.publish_after_commit([ SecureRandom.uuid ])
    end
    assert_empty publisher.published
  end

  test "enqueue_and_publish_after_commit! publishes only after the outermost commit" do
    id = nil
    ActiveRecord::Base.transaction do
      ActiveRecord::Base.transaction(requires_new: true) do
        id = CoachApp::Outbox.enqueue_and_publish_after_commit!(kind: "push", payload: {})
      end
      assert_empty publisher.published
    end

    assert_equal 1, publisher.published.size
    assert_not_nil OutboxMessage.find(id).published_at
  end

  test "enqueue_and_publish_after_commit! publishes nothing on a rollback" do
    ActiveRecord::Base.transaction do
      CoachApp::Outbox.enqueue_and_publish_after_commit!(kind: "push", payload: {})
      raise ActiveRecord::Rollback
    end

    assert_empty publisher.published
    assert_equal 0, OutboxMessage.count
  end

  test "enqueue_and_publish_after_commit! publishes at once with no transaction open" do
    id = CoachApp::Outbox.enqueue_and_publish_after_commit!(kind: "email", payload: {})

    assert_equal 1, publisher.published.size
    assert_not_nil OutboxMessage.find(id).published_at
  end

  def many(count)
    notifications = Array.new(count) { { id: SecureRandom.uuid, recipient_type: "client", recipient_id: SecureRandom.uuid, type: "t", title: "ع", title_en: "T", body: "ن", body_en: "B", data: { screen: "x" }, created_at: Time.current } }
    { notifications: notifications, messages: notifications.map { { id: SecureRandom.uuid, kind: "push", payload: { notificationId: _1[:id] }, created_at: Time.current } } }
  end

  test "save_all! takes as many trips for a hundred messages as for one" do
    one, hundred = [ 1, 100 ].map { |count| many(count).then { |rows| trips { OutboxMessage.transaction { CoachApp::Outbox.save_all!(**rows) } }.size } }
    assert_equal one, hundred
    assert_operator one, :<=, 5 # begin, two inserts, commit, one stamp
    assert_equal 101, publisher.published.size
    assert_equal [ 101, 101, 0 ], [ Notification.count, OutboxMessage.count, OutboxMessage.where(published_at: nil).count ]
  end

  test "save_all! publishes in order, after the commit" do
    rows = many(5)
    OutboxMessage.transaction do
      CoachApp::Outbox.save_all!(**rows)
      assert_empty publisher.published
    end
    assert_equal rows[:messages].map { { outboxId: _1[:id] }.to_json }, publisher.published.pluck(:body)
    assert_equal({ "notificationId" => rows[:notifications].first[:id] }, OutboxMessage.find(rows[:messages].first[:id]).payload)
  end

  test "save_all! saves and publishes nothing on a rollback" do
    OutboxMessage.transaction do
      CoachApp::Outbox.save_all!(**many(2))
      raise ActiveRecord::Rollback
    end
    assert_empty publisher.published
    assert_equal [ 0, 0 ], [ Notification.count, OutboxMessage.count ]
  end

  test "save_all!: only a message that couldn't be published stays unstamped" do
    rows = many(3)
    publisher.fail_with, publisher.fail_times = RuntimeError.new("down"), 1
    CoachApp::Outbox.save_all!(**rows)
    assert_equal [ rows[:messages].first[:id] ], OutboxMessage.where(published_at: nil).ids
    assert_nothing_raised { CoachApp::Outbox.save_all!(notifications: [], messages: []) }
  end
end
