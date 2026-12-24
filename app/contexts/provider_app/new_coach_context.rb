# Query shape: one query: the session by its id (session_slots_pkey) with its sport's key, and who holds the phone, looked up by
# phone (gym_users_phone_unique, partial unique index of current members). Locks: none here; the save is AcademyCoaches.add!
# (its sports lock, approved 2026-12-21) and SessionChangeWriter (the coach-calendar lock, approved 2026-12-19), in one
# transaction (A4-Q2, approved by the project owner 2026-12-23).
module ProviderApp
  # A4: what adding a coach from a session needs before the coach is saved.
  class NewCoachContext < ApplicationContext
    # `member_name`: a current (not removed) member of this academy with that phone. `taken`: a current member anywhere has it.
    Loaded = Data.define(:session_id, :branch_id, :sport_key, :member_name, :taken)

    SQL = <<~SQL.freeze
      SELECT s.id AS session_id, s.branch_id, sp.key AS sport_key,
             (SELECT g.name FROM gym_users g WHERE g.phone = :phone AND g.status <> 'removed' AND g.provider_id = s.provider_id LIMIT 1) AS member_name,
             EXISTS (SELECT 1 FROM gym_users g WHERE g.phone = :phone AND g.status <> 'removed') AS taken
      FROM session_slots s
      LEFT JOIN sports sp ON sp.id = s.sport_id
      WHERE s.id = CAST(:session_id AS uuid) AND s.provider_id = :provider_id
    SQL

    # Nil when the provider has no such session.
    def self.load(provider_id:, session_id:, phone:)
      return nil unless uuid(session_id)

      found = rows(SQL, provider_id: provider_id, session_id: session_id, phone: phone).first
      found && Loaded.new(**found.symbolize_keys)
    end
  end
end
