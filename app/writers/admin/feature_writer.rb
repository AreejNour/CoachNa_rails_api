# Locks: none. A click says On or Off, never "the other one", so if two admins click at once the last one wins. Approved 2026-12-19.
module Admin
  # Saves one switch, creating its row if it is missing.
  class FeatureWriter
    def self.save!(key:, enabled:, admin_id:)
      now = Time.current
      AppFeature.upsert({ key: key, enabled: enabled, updated_by_admin_id: admin_id, created_at: now, updated_at: now },
                        update_only: %i[enabled updated_by_admin_id])
    end
  end
end
