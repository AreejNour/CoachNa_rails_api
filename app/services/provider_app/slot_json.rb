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
        **PlaceFacts.json(slot), # wholePlace, covered (D1)
        sport:       slot.sport_key,
        capacity:    slot.capacity,
        bookedCount: slot.booked_count,
        status:      slot.status,
        # Takes no new bookings (its weekly time, coach or type is gone); whoever is in it stays.
        closed:      slot.closed?,
        # C (migration 0134): kind and audience null while undecided; whether its weekly time leaves something open; its place;
        # `decidedBy`: whom the deciding booking was for (SessionRowDto.decided_by), null when the bookings aren't loaded here.
        **open_json(slot)
      }
    end

    def self.open_json(slot)
      return {} unless slot.has_attribute?(:decided_at)

      { decided: !slot.kind.nil?, openTime: slot.rule&.open? || false, place: slot.place,
        decidedBy: (SessionRowDto.decided_by(slot) if slot.association(:bookings).loaded?) }
    end
    private_class_method :open_json
  end
end
