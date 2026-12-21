# Locks: none. A click says Shown or Hidden, never "the other one", so if two admins click at once the last one wins. Approved 2026-12-21.
module Admin
  # Saves one sport's switch, creating its row if it is missing.
  class SportSwitchWriter
    def self.save!(sport:, shown:, admin_id:)
      now = Time.current
      AppSport.upsert({ sport: sport, shown: shown, updated_by_admin_id: admin_id, created_at: now, updated_at: now },
                      update_only: %i[shown updated_by_admin_id])
    end
  end
end
