# Lock: the place's own row, FOR NO KEY UPDATE, taken first in the save's transaction (lock_place!, before the read): an owner and
# an admin saving at the same moment are one after the other, and the last save's list wins, never a mix of both. Bookings
# (FOR KEY SHARE through foreign keys) do not wait for it. Decision (L1), approved by the project owner 2026-12-23
# (docs/superpowers/plans/2026-12-22-b-age-rules.md, Task 0: the second saver waits about 0.5 ms).
module ProviderApp
  # B: replaces a place's whole list of age rules: one delete and one insert.
  class AgeRulesWriter
    def self.lock_place!(provider_id)
      ActiveRecord::Base.lease_connection.select_value(
        ActiveRecord::Base.sanitize_sql_array([ "SELECT id FROM providers WHERE id = ? FOR NO KEY UPDATE", provider_id ])
      )
    end

    # Runs inside the orchestrator's transaction, after lock_place!. `place` (D2): the place's own columns to set, or nil.
    def self.save!(provider_id:, rows:, place: nil)
      ProviderAgeRule.where(provider_id: provider_id).delete_all
      ProviderAgeRule.insert_all!(rows) if rows.any? # one statement for the whole list
      # The row lock_place! holds.
      Provider.where(id: provider_id).update_all(place) if place
    end
  end
end
