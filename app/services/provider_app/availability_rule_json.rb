module ProviderApp
  # Serialises an AvailabilityRule to a camelCase hash for the API response.
  module AvailabilityRuleJson
    # `next_booked`: places booked in the rule's next session (the weekly list passes it).
    def self.call(rule, next_booked: nil)
      {
        id:        rule.id,
        branchId:  rule.branch_id,
        coachId:   rule.coach_id,
        kind:      rule.kind,
        weekday:   rule.weekday,
        startTime: rule.start_time.strftime("%H:%M"),
        endTime:   rule.end_time.strftime("%H:%M"),
        audience:  rule.audience,
        sport:     rule.sport,
        capacity:  rule.capacity,
        memberSeats: rule.member_seats,
        nextBooked: next_booked.to_i,
        note:      rule.note,
        published: rule.published
      }
    end
  end
end
