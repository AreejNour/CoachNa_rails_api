module ProviderApp
  # Serialises a SessionSlot to a camelCase hash for the API response.
  module SlotJson
    def self.call(slot)
      {
        id:          slot.id,
        branchId:    slot.branch_id,
        coachId:     slot.coach_id,
        kind:        slot.kind,
        startsAt:    slot.starts_at.iso8601,
        endsAt:      slot.ends_at.iso8601,
        audience:    slot.audience,
        sport:       slot.sport,
        capacity:    slot.capacity,
        bookedCount: slot.booked_count,
        status:      slot.status
      }
    end
  end
end
