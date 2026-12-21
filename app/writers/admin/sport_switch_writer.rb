# Locks: none. A click says Shown or Hidden, never "the other one", so if two admins click at once the last one wins. Approved 2026-12-21.
module Admin
  # Saves one sport's switch: `sports.shown`, found by its key. False when there is no such sport.
  class SportSwitchWriter
    def self.save!(sport:, shown:, admin_id:)
      Sport.where(key: sport).update_all(shown: shown, updated_by_admin_id: admin_id, updated_at: Time.current) == 1
    end
  end
end
