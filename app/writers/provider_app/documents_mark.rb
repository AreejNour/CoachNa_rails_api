# Query shape: option C, one statement calling the SQL refresh function. Approved 2026-12-23.
# Locks: the academy's provider_sports rows it refreshes, FOR NO KEY UPDATE, in (provider_id, sport_id) order (inside the
# function). Approved 2026-12-23.
module ProviderApp
  # A3: the one Rails entry point to the saved "documents approved" mark (provider_sports.documents_approved), worked out by
  # the SQL function academy_set_approved (coaches_api drizzle/pending/a3_documents_approved.sql). Every save that can change
  # an academy's sets calls it as the LAST statement of its transaction, so a save waiting for the lock sees the one before.
  module DocumentsMark
    class << self
      # Refreshes one academy (`sport_ids` nil = all its sports). Returns the ids of the sports whose mark went false -> true
      # ("sport opened").
      def refresh!(provider_id:, sport_ids: nil)
        connection = in_transaction!
        list = sport_ids && "{#{sport_ids.compact.join(',')}}"
        select(connection, [ "SELECT refresh_documents_approved(?::uuid, ?::uuid[])", provider_id, list ]) || []
      end

      # Refreshes every academy of one sport (an admin added, edited or removed one of its documents). Returns the rows changed.
      def refresh_sport!(sport_id:)
        connection = in_transaction!
        select(connection, [ "SELECT refresh_documents_approved_of_sport(?::uuid)", sport_id ])
      end

      private

      # A savepoint or a real transaction of the caller's; the test suite's own outer transaction is not joinable, so it doesn't count.
      def in_transaction!
        connection = ActiveRecord::Base.lease_connection
        raise ArgumentError, "inside a transaction" unless connection.current_transaction.joinable?

        connection
      end

      # Never from the query cache: the function writes. The cache is emptied after, so rows read again are the new ones.
      def select(connection, statement)
        value = connection.uncached { connection.select_all(ActiveRecord::Base.sanitize_sql_array(statement), "Documents mark").cast_values.first }
        connection.clear_query_cache
        value
      end
    end
  end
end
