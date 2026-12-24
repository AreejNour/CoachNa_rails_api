# Query shape: one versioned UPDATE of the branch row by its primary key and provider (branches_pkey; 7.7 ms measured in
# Task 0). Locks: none (the update checks the row's xmin). Approved by the project owner 2026-12-24.
module ProviderApp
  # Packages per branch: saves a branch's single-session prices.
  class BranchSinglePricesWriter
    Changed = Class.new(StandardError)
    COLUMNS = %i[single_group_price_piastres single_private_price_piastres].freeze

    # `changes`: column => value (BranchSinglePricesInputValidator). Changed when the row changed since it was read.
    def self.save!(provider_id:, branch_id:, version:, changes:)
      sets = changes.keys.map { |column| raise ArgumentError unless COLUMNS.include?(column); "#{column} = :#{column}" }
      binds = changes.merge(id: branch_id, provider_id: provider_id, version: version.to_s, now: Time.current)
      statement = ActiveRecord::Base.sanitize_sql_array([ <<~SQL, binds ])
        UPDATE branches SET #{sets.join(", ")}, updated_at = :now
        WHERE id = :id AND provider_id = :provider_id AND xmin::text = :version
      SQL
      raise Changed unless ActiveRecord::Base.lease_connection.update(statement, "Branch single prices") == 1
    end
  end
end
