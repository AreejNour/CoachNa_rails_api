# Counts what is really sent to the database: every statement, BEGIN and COMMIT too; not Rails' own column lookups
# or what its query cache answers.
module Trips
  # The statements the block sends, in order.
  def trips(&block)
    sent = []
    count = ->(*, payload) { sent << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(count, "sql.active_record", &block)
    sent
  end

  # For the layers that only think: validators, DTOs, services, mappers.
  def assert_no_trips(&block)
    result = nil
    sent = trips { result = block.call }
    assert_empty sent, "this layer must not use the database"
    result
  end
end
