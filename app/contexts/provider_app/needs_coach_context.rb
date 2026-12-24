# Query shape: one query of plain rows, through the partial index session_slots_needs_coach_idx (provider_id, starts_at) WHERE
# coach_id IS NULL AND booked_count > 0 AND status <> 'cancelled' (migration 0133). Each joined row is looked up by its id.
# Measured in A4 Task 0 (5.1 / 5.5 ms; 8.3 ms and 30x more index entries without the index) and approved with the plan by the
# project owner 2026-12-23. `sports` (11 rows) is read whole on purpose, as in SessionListContext (approved 2026-12-21).
# Query shape: "booked" means a paid booking (EXISTS on bookings by bookings_slot_idx, status 'booked'), not a seat held while
# paying, which booked_count also counts; `booked_count > 0` stays so the partial index still narrows first. Approved 2026-12-24.
module ProviderApp
  # A4 "Needs a coach": an academy's sessions still to come that somebody booked (paid) and nobody runs yet ("the academy will
  # choose"), soonest first. No bookings are read: the list shows the count.
  class NeedsCoachContext < ApplicationContext
    SESSION = SessionListContext::SESSION

    SQL = <<~SQL.freeze
      SELECT #{SESSION.map { "s.#{_1}" }.join(", ")}, p.name AS branch_name, r.member_seats AS rule_member_seats, sp.key AS sport_key
      FROM session_slots s
      CROSS JOIN LATERAL (SELECT name FROM branches WHERE id = s.branch_id OFFSET 0) p
      LEFT JOIN LATERAL (SELECT member_seats FROM availability_rules WHERE id = s.rule_id OFFSET 0) r ON true
      LEFT JOIN sports sp ON sp.id = s.sport_id
      WHERE s.provider_id = :provider_id AND s.coach_id IS NULL AND s.booked_count > 0 AND s.status <> 'cancelled' AND s.starts_at > :now
        AND EXISTS (SELECT 1 FROM bookings b WHERE b.slot_id = s.id AND b.status = 'booked')
      ORDER BY s.starts_at, s.id
    SQL

    # SessionSlot models with their branch, rule, sport and no bookings loaded, so SessionRowDto asks the database nothing.
    def self.load(provider_id:, now: Time.current)
      rows(SQL, provider_id: provider_id, now: now).map do |row|
        slot = SessionSlot.instantiate(row.slice(*SESSION))
        slot.association(:branch).target = Branch.instantiate("id" => row["branch_id"], "name" => row["branch_name"])
        slot.association(:rule).target = (AvailabilityRule.instantiate("id" => row["rule_id"], "member_seats" => row["rule_member_seats"]) if row["rule_id"])
        slot.association(:sport).target = (Sport.instantiate("id" => row["sport_id"], "key" => row["sport_key"]) if row["sport_id"])
        slot.association(:coach).target = nil
        slot.association(:bookings).target = []
        slot
      end
    end
  end
end
