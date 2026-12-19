require "test_helper"

# Commits for real (no wrapping transaction) so a second connection can hold the worker's row lock.
class CoachApp::OutboxLockTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup { CoachApp::QueuePublisher.adapter = CoachApp::QueuePublisher::TestAdapter.new }

  teardown do
    CoachApp::QueuePublisher.adapter = nil
    OutboxMessage.delete_all
  end

  test "publish_after_commit does not wait on a row the worker has locked" do
    id = CoachApp::Outbox.enqueue!(kind: "push", payload: {})
    locked = Queue.new
    release = Queue.new

    worker = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        OutboxMessage.transaction do
          OutboxMessage.lock("FOR UPDATE").find(id)
          locked << true
          release.pop
        end
      end
    end
    locked.pop

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    CoachApp::Outbox.publish_after_commit([ id ])
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    release << true
    worker.join

    assert_operator elapsed, :<, 1.0
    assert_nil OutboxMessage.find(id).published_at
  end

  test "save_all! does not wait either: the row the worker holds is the worker's to stamp" do
    rows = Array.new(2) { { id: SecureRandom.uuid, kind: "push", payload: {}, created_at: Time.current } }
    publisher = CoachApp::QueuePublisher.adapter
    holder = PG.connect(ActiveRecord::Base.connection_db_config.configuration_hash.then { { host: _1[:host], port: _1[:port], dbname: _1[:database], user: _1[:username], password: _1[:password] }.compact })
    taken = false
    publisher.define_singleton_method(:publish) do |**message|
      unless taken
        holder.exec("BEGIN")
        holder.exec_params("SELECT id FROM outbox_messages WHERE id = $1 FOR UPDATE", [ rows.first[:id] ])
        taken = true
      end
      super(**message)
    end
    Timeout.timeout(5) { CoachApp::Outbox.save_all!(notifications: [], messages: rows) }
    assert_equal [ rows.first[:id] ], OutboxMessage.where(published_at: nil).ids
  ensure
    holder&.close
  end
end
