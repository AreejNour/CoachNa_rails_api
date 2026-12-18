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

  # Every table the block's statements read in full. Call it with enough rows of others in the tables: Postgres reads a
  # small table whole whatever its indexes are.
  def full_scans(&block)
    db = ActiveRecord::Base.lease_connection
    sent = []
    keep = ->(*, payload) { sent << [ payload[:sql], payload[:type_casted_binds] ] unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(keep, "sql.active_record", &block)
    sent.select { |sql, _| sql.match?(/\A\s*(SELECT|WITH|UPDATE|DELETE)/i) }.flat_map do |sql, binds|
      binds = binds.call if binds.respond_to?(:call)
      asked = sql.gsub(/\$(\d+)/) { db.quote(binds[$1.to_i - 1]) }
      db.select_values("EXPLAIN #{asked}").filter_map { _1[/Seq Scan on (\w+)/, 1] }
    end.uniq
  end
end
